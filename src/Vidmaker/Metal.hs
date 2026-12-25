{-# LANGUAGE CPP #-}
#if defined(darwin_HOST_OS)
{-# LANGUAGE ForeignFunctionInterface #-}
{-# LANGUAGE TemplateHaskell #-}
#endif
-- | The renderer on the GPU, through Metal (macOS on Apple silicon).
--
-- 'renderSceneGpu' draws the same picture as 'Vidmaker.Render.renderScene',
-- which stays the reference: same passes, same sampling, in single precision.
-- The shading is cbits/shade.metal, compiled when the 'Gpu' is made; the
-- Objective-C in cbits/vidmaker_metal.m drives Metal.
--
-- What the GPU cannot take as functions is tabulated per frame: 'sceneWorld'
-- and 'sceneBackdrop' over 128 x 256 directions, and each object's
-- 'objLocal' / 'objTangent' at its vertices (exact when they are affine, as
-- the ones in "Vidmaker.Scene" are). At most four lights may cast shadows.
module Vidmaker.Metal (Gpu, newGpu, renderSceneGpu) where

import Codec.Picture (Image (..), PixelRGB8)
#if defined(darwin_HOST_OS)
import Control.Concurrent.MVar (MVar, newMVar, withMVar)
import Control.Monad (foldM_, forM_, when)
import Data.List (foldl')
import qualified Data.Vector as V
import qualified Data.Vector.Storable as SV
import qualified Data.Vector.Storable.Mutable as SM
import Data.Word (Word8)
import Foreign.C.String (CString, peekCString, withCString)
import Foreign.C.Types (CDouble (..), CFloat (..), CInt (..), CUChar (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (Ptr, castPtr, nullPtr)
import Language.Haskell.TH (runIO, stringE)
import Language.Haskell.TH.Syntax (addDependentFile)
import Vidmaker.Mesh (Tri (..))
import Vidmaker.Scene
import Vidmaker.Vec

-- | A Metal device with the renderer's shaders compiled. Rendering with one
-- 'Gpu' from several threads is safe: frames take turns on it.
data Gpu = Gpu (Ptr ()) (MVar ())

foreign import ccall safe "vm_create" c_create :: CString -> CString -> CInt -> IO (Ptr ())
foreign import ccall safe "vm_render" c_render
  :: Ptr () -> CInt -> CInt
  -> Ptr CFloat -> CInt -> Ptr CFloat -> CInt -> Ptr CFloat -> CInt -> Ptr CFloat -> CInt -> Ptr CFloat -> CInt
  -> Ptr CFloat -> Ptr CFloat -> CInt -> CInt
  -> CDouble -> Ptr CUChar -> CString -> CInt -> IO CInt

shaderSource :: String
shaderSource = $(addDependentFile "cbits/shade.metal" >> runIO (readFile "cbits/shade.metal") >>= stringE)

-- | Open the default GPU. Left says why not (no Metal device, or a shader error).
newGpu :: IO (Either String Gpu)
newGpu = allocaBytes 4096 $ \err -> withCString shaderSource $ \source -> do
  context <- c_create source err 4096
  if context == nullPtr then Left <$> peekCString err else Right . Gpu context <$> newMVar ()

skyW, skyH :: Int
skyW = 128
skyH = 256

-- | A function of direction as a table: azimuth across, height (z) up.
bake :: (V3 -> V3) -> IO (SV.Vector Float)
bake f = do
  table <- SM.unsafeNew (skyW * skyH * 4)
  forM_ [0 .. skyH - 1] $ \j -> forM_ [0 .. skyW - 1] $ \i -> do
    let z = (fromIntegral j + 0.5) / fromIntegral skyH * 2 - 1
        r = sqrt (max 0 (1 - z * z))
        a = (fromIntegral i + 0.5) / fromIntegral skyW * 2 * pi
        V3 x y w = f (V3 (r * cos a) (r * sin a) z)
        o = (j * skyW + i) * 4
    SM.unsafeWrite table o (realToFrac x)
    SM.unsafeWrite table (o + 1) (realToFrac y)
    SM.unsafeWrite table (o + 2) (realToFrac w)
    SM.unsafeWrite table (o + 3) 1
  SV.unsafeFreeze table

floats :: [Double] -> SV.Vector Float
floats = SV.fromList . map realToFrac

v3 :: V3 -> [Double]
v3 (V3 x y z) = [x, y, z]

-- | Render a scene at the given width and height in pixels.
renderSceneGpu :: Gpu -> Int -> Int -> Scene -> IO (Image PixelRGB8)
renderSceneGpu (Gpu context lock) w h scene = do
  let objects = sceneObjects scene
      triangles = sum (map (V.length . objMesh) objects)
      cam = sceneCamera scene
      focal = fromIntegral (2 * w) * camLens cam / 36
  -- Thirteen floats a vertex: position, normal, local position, highlight
  -- direction (in world axes), object number.
  verts <- SM.unsafeNew (max 1 (triangles * 39)) :: IO (SM.IOVector Float)
  let put i (V3 x y z) = do
        SM.unsafeWrite verts i (realToFrac x)
        SM.unsafeWrite verts (i + 1) (realToFrac y)
        SM.unsafeWrite verts (i + 2) (realToFrac z)
      vertex o number i p n = do
        let local = objLocal o p
        put i p
        put (i + 3) n
        put (i + 6) local
        put (i + 9) (objWorldDir o (objTangent o local))
        SM.unsafeWrite verts (i + 12) number
  foldM_ (\offset (number, o) -> do
            V.imapM_ (\t (Tri a b c na nb nc) -> do
                        let i = offset + t * 39
                        vertex o number i a na
                        vertex o number (i + 13) b nb
                        vertex o number (i + 26) c nc) (objMesh o)
            pure (offset + 39 * V.length (objMesh o))) 0 (zip [0 ..] objects)
  -- A sphere round everything, as in Vidmaker.Render.
  let grow (V3 a b c, V3 d e f) (Tri (V3 x y z) _ _ _ _ _) = low `seq` high `seq` (low, high)
        where low = V3 (min a x) (min b y) (min c z); high = V3 (max d x) (max e y) (max f z)
      (lo, hi) = foldl' (V.foldl' grow) (V3 1e30 1e30 1e30, V3 (-1e30) (-1e30) (-1e30)) (map objMesh objects)
      centre = 0.5 *^ (lo ^+^ hi)
      radius = if triangles == 0 then 1 else max 1e-6 (0.5 * norm (hi ^-^ lo))
      shadowed = [l | l <- sceneLights scene, lightShadow l, triangles > 0]
      shadowCamera l =
        let c = lookAt (lightCentre l) centre 50
            distance = max (radius * 1.05) (norm (centre ^-^ lightCentre l))
            f = 0.9 * 1024 / 2 * sqrt (distance * distance - radius * radius) / radius
        in v3 (camPosition c) ++ v3 (camRight c) ++ v3 (camUp c) ++ v3 (camForward c) ++ [f, 0, 0, 0]
      light (l, index) =
        v3 (lightCentre l) ++ v3 (lightX l) ++ v3 (lightY l) ++ v3 (lightFacing l) ++ [lightHalfX l, lightHalfY l]
          ++ v3 (lightRadiance l) ++ [if lightFloor l then 1 else 0, index, 0, 0, 0, 0, 0]
      numbered = go (0 :: Int) (sceneLights scene)
        where go _ [] = []
              go n (l : more) | lightShadow l && triangles > 0 = (l, fromIntegral n) : go (n + 1) more
                              | otherwise = (l, -1) : go n more
      objectNumbersOf o =
        let m = objMaterial o
        in v3 (matF0 m) ++ v3 (matDiffuse m) ++ [matRoughness m, matAnisotropy m, matBump m]
             ++ v3 (objWorldDir o (V3 1 0 0)) ++ v3 (objWorldDir o (V3 0 1 0)) ++ v3 (objWorldDir o (V3 0 0 1)) ++ [0, 0]
      ground = case sceneFloor scene of
        Just (Floor m matte) -> [1] ++ v3 (matF0 m) ++ v3 (matDiffuse m) ++ [matRoughness m, matAnisotropy m, matte]
        Nothing -> replicate 10 0
      sceneNumbers = floats (v3 (camPosition cam) ++ v3 (camRight cam) ++ v3 (camUp cam) ++ v3 (camForward cam)
        ++ [focal, fromIntegral (2 * w), fromIntegral (2 * h), fromIntegral (length (sceneLights scene))]
        ++ ground ++ [sceneOcclusion scene, 0.045 * radius, 1024, 0.012 * radius, 0, 0])
      lightNumbers = floats (concatMap light numbered)
      shadowNumbers = floats (concatMap shadowCamera shadowed)
      objectNumbers = floats (concatMap objectNumbersOf objects)
      count = fromIntegral . length
  when (length shadowed > 4) (ioError (userError "the Metal renderer takes at most four shadow-casting lights"))
  world <- bake (sceneWorld scene)
  backdrop <- bake (sceneBackdrop scene)
  frozen <- SV.unsafeFreeze verts
  out <- SM.unsafeNew (w * h * 3) :: IO (SM.IOVector Word8)
  let with :: SV.Vector Float -> (Ptr CFloat -> IO a) -> IO a
      with v = SV.unsafeWith v . (. castPtr)
  message <- withMVar lock $ \_ ->
    with frozen $ \pv -> with sceneNumbers $ \ps -> with lightNumbers $ \pl -> with shadowNumbers $ \ph ->
      with objectNumbers $ \po -> with world $ \pw -> with backdrop $ \pb ->
        SM.unsafeWith out $ \pixels -> allocaBytes 1024 $ \err -> do
          status <- c_render context (fromIntegral w) (fromIntegral h)
            pv (fromIntegral (triangles * 3)) ps (fromIntegral (SV.length sceneNumbers))
            pl (count numbered) ph (count shadowed) po (count objects)
            pw pb (fromIntegral skyW) (fromIntegral skyH)
            (realToFrac (sceneExposure scene)) (castPtr pixels) err 1024
          if status == 0 then pure Nothing else Just <$> peekCString err
  maybe (pure ()) (ioError . userError) message
  Image w h <$> SV.unsafeFreeze out
#else
import Vidmaker.Scene (Scene)

-- | Metal exists only on macOS: here there is never a 'Gpu'.
data Gpu = Gpu

newGpu :: IO (Either String Gpu)
newGpu = pure (Left "the Metal renderer needs macOS")

renderSceneGpu :: Gpu -> Int -> Int -> Scene -> IO (Image PixelRGB8)
renderSceneGpu _ _ _ _ = ioError (userError "the Metal renderer needs macOS")
#endif
