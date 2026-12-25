{-# LANGUAGE BangPatterns #-}
-- | The renderer: a scene to an image.
--
-- A rasterizer, not a path tracer. Visibility is a z-buffer; each visible
-- point is then lit physically: a matte (Lambert) colour under anisotropic
-- GGX microfacets (Blender's roughness and anisotropy mappings, Smith
-- shadowing, Schlick Fresnel), every area light integrated over its
-- rectangle, and the world sampled along the reflection lobe. Lights marked
-- 'lightShadow' are blocked by objects (a shadow map each), and
-- 'sceneOcclusion' darkens creases and the ground under parts. The floor
-- mirrors a second, flipped pass of the objects. 2 x 2 supersampling, then a
-- filmic tone map.
--
-- Not modelled: objects reflecting each other, depth of field, motion blur.
module Vidmaker.Render (renderScene) where

import Codec.Picture (Image, PixelRGB8 (..), generateImage)
import Control.Monad (forM_, when)
import Control.Monad.ST (runST)
import Data.Bits (shiftR, xor, (.&.))
import qualified Data.Vector as V
import qualified Data.Vector.Unboxed as U
import qualified Data.Vector.Unboxed.Mutable as M
import Data.Word (Word8)
import Vidmaker.Mesh (Tri (..), transform)
import Vidmaker.Scene
import Vidmaker.Vec

-- Shading -------------------------------------------------------------------------

-- | Cook-Torrance GGX times the cosine. Alpha is roughness squared, and
-- anisotropy squeezes it by sqrt (1 - 0.9 aniso), as in Blender.
specular :: Material -> V3 -> V3 -> V3 -> V3 -> V3 -> V3
specular m t b n v l
  | nl <= 0 || nv <= 0 = zero
  | otherwise = (dist * g1 nl * g1 nv / (4 * nv)) *^ fresnel m (dot v h)
  where
    h = normalize (v ^+^ l)
    nl = dot n l
    nv = dot n v
    alpha = max 1e-4 (matRoughness m * matRoughness m)
    aspect = sqrt (1 - 0.9 * matAnisotropy m)
    ax = alpha / aspect
    ay = alpha * aspect
    hx = dot h t / ax
    hy = dot h b / ay
    hz = dot h n
    dd = hx * hx + hy * hy + hz * hz
    dist = 1 / (pi * ax * ay * dd * dd)
    g1 c = 2 * c / (c + sqrt (alpha * alpha + (1 - alpha * alpha) * c * c))

fresnel :: Material -> Double -> V3
fresnel m c = matF0 m ^+^ (((1 - max 0 c) ** 5) *^ (V3 1 1 1 ^-^ matF0 m))

-- | A repeatable number in [0, 1) from an integer.
hash :: Int -> Double
hash x0 =
  let x1 = (x0 `xor` (x0 `shiftR` 16)) * 0x45d9f3b
      x2 = (x1 `xor` (x1 `shiftR` 16)) * 0x45d9f3b
      x3 = x2 `xor` (x2 `shiftR` 16)
  in fromIntegral (x3 .&. 0xffffff) / 16777216

-- | Smooth value noise in [-1, 1] over 3D lattice cells.
noise3 :: Int -> V3 -> Double
noise3 seed (V3 x y z) =
  let (ix, fx) = cell x; (iy, fy) = cell y; (iz, fz) = cell z
      corner i j k = 2 * hash (seed + (ix + i) * 73856093 + (iy + j) * 19349663 + (iz + k) * 83492791) - 1
      lerp a b t = a + (b - a) * t
      sx = fx * fx * (3 - 2 * fx); sy = fy * fy * (3 - 2 * fy); sz = fz * fz * (3 - 2 * fz)
      layer k = lerp (lerp (corner 0 0 k) (corner 1 0 k) sx) (lerp (corner 0 1 k) (corner 1 1 k) sx) sy
  in lerp (layer 0) (layer 1) sz
  where cell a = let i = floor a :: Int in (i, a - fromIntegral i)

-- | The machining texture: the normal tilted by noise of ~0.07 mm cells fixed
-- to the object.
bumped :: Object -> V3 -> V3 -> V3
bumped o p n
  | strength == 0 = n
  | otherwise =
      let q = 15 *^ objLocal o p
          g = objWorldDir o (V3 (noise3 1 q) (noise3 2 q) (noise3 3 q))
          tilt = g ^-^ (dot g n *^ n)
      in normalize (n ^+^ (strength *^ tilt))
  where strength = matBump (objMaterial o)

-- | Light leaving a point toward the viewer: each area light integrated over
-- its rectangle (4 x 4 jittered points), times how much of it reaches the
-- point, plus the world: along the GGX lobe for the sheen, and averaged over
-- the hemisphere for the matte colour, dimmed by the occlusion @ao@.
shade :: Material -> (V3 -> V3) -> [(Light, V3 -> Double)] -> Double -> Int -> V3 -> V3 -> V3 -> V3 -> V3
shade m worldAt ls ao k tangentHint p n v =
  let t = normalize (tangentHint ^-^ (dot tangentHint n *^ n))
      b = cross n t
      jx = hash (k * 2 + 1); jy = hash (k * 2 + 2)
      grid = [((fromIntegral i + jx) / 4, (fromIntegral j + jy) / 4) | i <- [0 .. 3 :: Int], j <- [0 .. 3 :: Int]]
      matte = (1 / pi) *^ matDiffuse m
      fromLight (li, reaches) = reaches p *^ vsum
        [ (cosl * dA / d2) *^ mulV (lightRadiance li) (specular m t b n v l ^+^ (max 0 (dot n l) *^ matte))
        | (u, w) <- grid
        , let q = lightCentre li ^+^ (((2 * u - 1) * lightHalfX li) *^ lightX li) ^+^ (((2 * w - 1) * lightHalfY li) *^ lightY li)
        , let toL = q ^-^ p
        , let d2 = dot toL toL
        , let l = (1 / sqrt d2) *^ toL
        , let cosl = negate (dot (lightFacing li) l)
        , cosl > 0 ]
        where dA = 4 * lightHalfX li * lightHalfY li / 16
      alpha = max 1e-4 (matRoughness m * matRoughness m)
      g1 c = 2 * c / (c + sqrt (alpha * alpha + (1 - alpha * alpha) * c * c))
      fromWorld = (1 / 16) *^ vsum
        [ mulV (worldAt l) ((g1 nl * g1 nv * vh / (nv * nh)) *^ fresnel m vh)
        | (u1, u2) <- grid
        , let th = atan (alpha * sqrt (u1 / (1 - u1 + 1e-9)))
        , let ph = 2 * pi * u2
        , let h = normalize ((sin th * cos ph) *^ t ^+^ (sin th * sin ph) *^ b ^+^ cos th *^ n)
        , let vh = dot v h
        , let l = (2 * vh) *^ h ^-^ v
        , let nl = dot n l; nv = max 1e-4 (dot n v); nh = max 1e-4 (dot n h)
        , vh > 0, nl > 0 ]
      -- A uniform sky of radiance L gives a matte surface albedo * L.
      sky = (1 / 5) *^ vsum (map worldAt (n : [normalize (n ^+^ (0.8 *^ d)) | d <- [t, b, negate 1 *^ t, negate 1 *^ b]]))
      ambient = if matDiffuse m == zero then zero else ao *^ mulV (matDiffuse m) sky
  in vsum (fromWorld : ambient : map fromLight ls)

shadeObject :: (V3 -> V3) -> [(Light, V3 -> Double)] -> Double -> Int -> Object -> V3 -> V3 -> V3 -> V3
shadeObject worldAt ls ao k o p n v =
  let hint = objWorldDir o (objTangent o (objLocal o p))
  in shade (objMaterial o) worldAt ls ao k hint p (bumped o p n) v

-- Rasterizing ---------------------------------------------------------------------

-- | Per pixel: triangle (-1 for none), perspective-correct barycentrics, and
-- depth along the camera's forward axis (1e30 where nothing is).
data GBuffer = GBuffer { gTri :: U.Vector Int, gB1, gB2, gDepth :: U.Vector Double }

rasterize :: Int -> Int -> Double -> Camera -> V.Vector Tri -> GBuffer
rasterize w h focal cam tris = runST $ do
  depth <- M.replicate (w * h) (1e30 :: Double)
  tri <- M.replicate (w * h) (-1 :: Int)
  u1 <- M.replicate (w * h) 0
  u2 <- M.replicate (w * h) 0
  V.iforM_ tris $ \i (Tri a b c _ _ _) -> do
    let (ax, ay, az) = project a; (bx, by, bz) = project b; (cx, cy, cz) = project c
        area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
    when (az > 0.1 && bz > 0.1 && cz > 0.1 && abs area > 1e-12) $ do
      let x0 = max 0 (floor (minimum [ax, bx, cx])); x1 = min (w - 1) (ceiling (maximum [ax, bx, cx]))
          y0 = max 0 (floor (minimum [ay, by, cy])); y1 = min (h - 1) (ceiling (maximum [ay, by, cy]))
      forM_ [y0 .. y1] $ \py -> forM_ [x0 .. x1] $ \px -> do
        let sx = fromIntegral px + 0.5; sy = fromIntegral py + 0.5
            w0 = ((bx - sx) * (cy - sy) - (by - sy) * (cx - sx)) / area
            w1 = ((cx - sx) * (ay - sy) - (cy - sy) * (ax - sx)) / area
            w2 = 1 - w0 - w1
        when (w0 >= 0 && w1 >= 0 && w2 >= 0) $ do
          let !iz = w0 / az + w1 / bz + w2 / cz
              k = py * w + px
          old <- M.read depth k
          when (1 / iz < old) $ do
            M.write depth k (1 / iz)
            M.write tri k i
            M.write u1 k ((w1 / bz) / iz)
            M.write u2 k ((w2 / cz) / iz)
  GBuffer <$> U.freeze tri <*> U.freeze u1 <*> U.freeze u2 <*> U.freeze depth
  where
    project p =
      let d = p ^-^ camPosition cam
          z = dot d (camForward cam)
      in ( fromIntegral w / 2 + focal * dot d (camRight cam) / z
         , fromIntegral h / 2 - focal * dot d (camUp cam) / z
         , z )

-- | Position and smoothed normal at a covered pixel, with the triangle's index.
surfaceAt :: V.Vector Tri -> GBuffer -> Int -> Maybe (Int, V3, V3)
surfaceAt tris g k =
  let i = gTri g U.! k
  in if i < 0 then Nothing else
       let Tri a b c na nb nc = tris V.! i
           u = gB1 g U.! k; v = gB2 g U.! k; s = 1 - u - v
       in Just (i, (s *^ a) ^+^ (u *^ b) ^+^ (v *^ c), normalize ((s *^ na) ^+^ (u *^ nb) ^+^ (v *^ nc)))

-- | All objects' triangles in one vector, with each triangle's object.
gather :: [Object] -> (V.Vector Tri, V.Vector Object)
gather os = (V.concat (map objMesh os), V.concat [V.replicate (V.length (objMesh o)) o | o <- os])

-- | How much of a light reaches a point, 0..1: a depth map from the light's
-- centre, compared at nine nearby texels for a soft edge.
shadowMap :: V.Vector Tri -> V3 -> Double -> Light -> V3 -> Double
shadowMap tris centre radius light =
  let size = 1024 :: Int
      cam = lookAt (lightCentre light) centre 50
      distance = max (radius * 1.05) (norm (centre ^-^ lightCentre light))
      focal = 0.9 * fromIntegral size / 2 * sqrt (distance * distance - radius * radius) / radius
      depths = gDepth (rasterize size size focal cam tris)
      bias = 0.012 * radius
      reaches p =
        let d = p ^-^ camPosition cam
            z = dot d (camForward cam)
            x = fromIntegral size / 2 + focal * dot d (camRight cam) / z
            y = fromIntegral size / 2 - focal * dot d (camUp cam) / z
            lit (dx, dy) =
              let ix = floor (x + dx) :: Int; iy = floor (y + dy) :: Int
              in if ix < 0 || iy < 0 || ix >= size || iy >= size then 1
                 else if z <= depths U.! (iy * size + ix) + bias then 1 else 0 :: Double
        in if z <= 0 then 1 else sum (map lit taps) / 9
  in reaches
  where taps = [(dx, dy) | dx <- [-1.5, 0, 1.5], dy <- [-1.5, 0, 1.5]]

-- The frame -----------------------------------------------------------------------

-- | Filmic tone map (Narkowicz's ACES fit) and sRGB encoding.
toByte :: Double -> Double -> Word8
toByte exposure x =
  let v = x * exposure
      a = (v * (2.51 * v + 0.03)) / (v * (2.43 * v + 0.59) + 0.14)
      s = if a <= 0.0031308 then 12.92 * a else 1.055 * (max 0 a ** (1 / 2.4)) - 0.055
  in fromIntegral (max 0 (min 255 (round (s * 255) :: Int)))

-- | Render a scene at the given width and height in pixels.
renderScene :: Int -> Int -> Scene -> Image PixelRGB8
renderScene w h scene =
  let ss = 2
      bw = w * ss; bh = h * ss
      cam = sceneCamera scene
      focal = fromIntegral bw * camLens cam / 36
      world = sceneWorld scene
      (tris, owners) = gather (sceneObjects scene)
      visible = rasterize bw bh focal cam tris
      -- A sphere round everything, for the shadow maps and the occlusion radius.
      corners = V.map (\(Tri a _ _ _ _ _) -> a) tris
      (lo, hi) = V.foldl' (\(V3 a b c, V3 d e f) (V3 x y z) -> (V3 (min a x) (min b y) (min c z), V3 (max d x) (max e y) (max f z)))
                          (V3 1e30 1e30 1e30, V3 (-1e30) (-1e30) (-1e30)) corners
      centre = 0.5 *^ (lo ^+^ hi)
      radius = if V.null tris then 1 else max 1e-6 (0.5 * norm (hi ^-^ lo))
      ls = [ (l, if lightShadow l && not (V.null tris) then shadowMap tris centre radius l else const 1)
           | l <- sceneLights scene ]
      dirAt px py = camForward cam
        ^+^ ((fromIntegral px + 0.5 - fromIntegral bw / 2) / focal) *^ camRight cam
        ^-^ ((fromIntegral py + 0.5 - fromIntegral bh / 2) / focal) *^ camUp cam
      -- Occlusion at a point: how many nearby visible points rise above its
      -- surface, within a radius scaled to the scene.
      reach = 0.045 * radius
      occlusion px py k p n
        | sceneOcclusion scene <= 0 = 1
        | otherwise =
            let z = max 1e-6 (dot (p ^-^ camPosition cam) (camForward cam))
                rpx = focal * reach / z
                spin = 2 * pi * hash (k * 3 + 7)
                blocked =
                  [ if hgt > 0.08 * reach && dist < 2.5 * reach then 1 - dist / (2.5 * reach) else 0 :: Double
                  | i <- [0 .. 11 :: Int]
                  , let r = rpx * sqrt ((fromIntegral i + 0.5) / 12)
                  , let a = spin + fromIntegral i * 2.39996
                  , let x = px + round (r * cos a); y = py + round (r * sin a)
                  , x >= 0, y >= 0, x < bw, y < bh
                  , let nz = gDepth visible U.! (y * bw + x)
                  , nz < 1e29
                  , let q = camPosition cam ^+^ (nz *^ dirAt x y)
                  , let hgt = dot (q ^-^ p) n
                  , let dist = norm (q ^-^ p) ]
            in 1 - sceneOcclusion scene * min 1 (2 * sum blocked / 12)
      -- The floor's reflection: the objects mirrored through z = 0, seen by
      -- this camera, lit by the mirrored studio.
      mirrored = [ o { objMesh = transform flipZ flipZ (objMesh o), objLocal = objLocal o . flipZ, objWorldDir = flipZ . objWorldDir o }
                 | o <- sceneObjects scene ]
      (mTris, mOwners) = gather mirrored
      mirrorLights = [ (l { lightCentre = flipZ (lightCentre l), lightX = flipZ (lightX l), lightY = flipZ (lightY l), lightFacing = flipZ (lightFacing l) }, const 1)
                     | l <- sceneLights scene ]
      mirrorBuffer = rasterize bw bh focal cam mTris
      mirrorColour k = case surfaceAt mTris mirrorBuffer k of
        Nothing -> Nothing
        Just (i, p, n) -> Just (shadeObject (world . flipZ) mirrorLights 1 k (mOwners V.! i) p n (normalize (camPosition cam ^-^ p)))
      mirrorColours = case sceneFloor scene of
        Just _ -> V.generate (bw * bh) mirrorColour
        Nothing -> V.empty
      blurredMirror px py =
        let samples = [c | dy <- [-4, -2 .. 4], dx <- [-4, -2 .. 4]
                         , let x = px + dx; y = py + dy, x >= 0, y >= 0, x < bw, y < bh
                         , Just c <- [mirrorColours V.! (y * bw + x)]]
        in if null samples then Nothing else Just ((1 / 25) *^ vsum samples)
      floorColour fl px py k d@(V3 _ _ dz) =
        let o = camPosition cam
            V3 _ _ oz = o
            p = o ^+^ ((negate oz / dz) *^ d)
            n = V3 0 0 1
            v = negate 1 *^ d
            m = floorMaterial fl
            floorLights = filter (lightFloor . fst) ls
            V3 f0 _ _ = matF0 m
            mirrorWeight = f0 + (1 - f0) * (1 - max 0 (dot n v)) ** 5
            glossy = case blurredMirror px py of
              Just c -> mirrorWeight *^ c ^+^ shade m (const zero) (map unshade floorLights) 1 k (V3 1 0 0) p n v
              Nothing -> shade m world floorLights 1 k (V3 1 0 0) p n v
            pool = vsum
              [ (reaches p * max 0 (dot n l) * max 0 (negate (dot (lightFacing li) l)) * (4 * lightHalfX li * lightHalfY li) / dd) *^ lightRadiance li
              | (li, reaches) <- floorLights, let toL = lightCentre li ^-^ p, let dd = dot toL toL, let l = normalize toL ]
            sky = occlusion px py k p n *^ world n
        in glossy ^+^ ((floorDiffuse fl / pi) *^ pool) ^+^ (floorDiffuse fl *^ sky)
      unshade (l, _) = (l, const 1)
      pixelColour px py =
        let k = py * bw + px
            d@(V3 _ _ dz) = normalize (dirAt px py)
        in case surfaceAt tris visible k of
             Just (i, p, n) -> shadeObject world ls (occlusion px py k p n) k (owners V.! i) p n (negate 1 *^ d)
             Nothing -> case sceneFloor scene of
               Just fl | dz < 0, V3 _ _ oz <- camPosition cam, oz > 0 -> floorColour fl px py k d
               _ -> sceneBackdrop scene d
      pixels = V.generate (bw * bh) (\k -> pixelColour (k `mod` bw) (k `div` bw))
      exposure = sceneExposure scene
  in generateImage (\x y ->
       let V3 r g b = (1 / fromIntegral (ss * ss)) *^ vsum
             [pixels V.! ((y * ss + j) * bw + x * ss + i) | j <- [0 .. ss - 1], i <- [0 .. ss - 1]]
       in PixelRGB8 (toByte exposure r) (toByte exposure g) (toByte exposure b)) w h
