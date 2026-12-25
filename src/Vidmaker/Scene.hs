-- | What a frame shows: objects, a floor, lights, a world and a camera.
-- Lengths are millimetres, z is up, light power is in watts as in Blender.
module Vidmaker.Scene
  ( Material (..), metal, gloss, plastic
  , Object (..), object, spunAbout
  , Light (..), areaLight
  , Floor (..)
  , Camera (..), lookAt
  , Scene (..)
  ) where

import Vidmaker.Mesh (Mesh, transform)
import Vidmaker.Vec

-- | A surface: a matte colour under a microfacet layer. 'matF0' is the
-- reflectance at normal incidence, roughness is Blender's (squared
-- internally), anisotropy 0..1 stretches highlights along the tangent, and
-- 'matBump' is the strength of a fine machining texture.
data Material = Material
  { matF0 :: !V3, matDiffuse :: !V3, matRoughness :: !Double, matAnisotropy :: !Double, matBump :: !Double }

-- | Bare metal of a colour.
metal :: V3 -> Double -> Material
metal colour roughness = Material colour zero roughness 0 0

-- | A dielectric gloss (4% reflectance) with no colour of its own, e.g. black acrylic.
gloss :: Double -> Material
gloss roughness = Material (V3 0.04 0.04 0.04) zero roughness 0 0

-- | Coloured plastic: a matte colour with a 4% sheen.
plastic :: V3 -> Double -> Material
plastic colour roughness = Material (V3 0.04 0.04 0.04) colour roughness 0 0

-- | A mesh in world space. 'objLocal' maps a world point back to the object's
-- own frame and 'objWorldDir' turns a local direction into a world one, so
-- surface detail (the bump, the tangent field) moves with the object.
data Object = Object
  { objMesh :: Mesh
  , objMaterial :: Material
  , objLocal :: V3 -> V3
  , objWorldDir :: V3 -> V3
  , objTangent :: V3 -> V3   -- ^ highlight direction at a local point, in local axes
  }

-- | An object where its mesh already is, with highlights running around its
-- z axis (a turned part).
object :: Material -> Mesh -> Object
object m mesh = Object mesh m id id (\(V3 x y _) -> if x * x + y * y < 1e-12 then V3 1 0 0 else V3 (negate y) x 0)

-- | The object turned about z by an angle in radians, then moved.
spunAbout :: Double -> V3 -> Object -> Object
spunAbout angle offset o = o
  { objMesh = transform (\p -> rotZ angle p ^+^ offset) (rotZ angle) (objMesh o)
  , objLocal = objLocal o . rotZ (negate angle) . (^-^ offset)
  , objWorldDir = rotZ angle . objWorldDir o }

-- | A rectangular area light. 'lightFloor' False keeps it off the floor
-- (Blender's light linking), so big soft sources don't mirror in it.
data Light = Light
  { lightCentre, lightX, lightY, lightFacing :: !V3
  , lightHalfX, lightHalfY :: !Double
  , lightRadiance :: !V3
  , lightFloor :: !Bool
  , lightShadow :: !Bool }   -- ^ objects block it (a shadow map); off by default

-- | @areaLight position target (width, height) watts colour@: aimed at the
-- target, its height axis as upright as that allows.
areaLight :: V3 -> V3 -> (Double, Double) -> Double -> V3 -> Light
areaLight position target (sx, sy) power colour =
  let facing = normalize (target ^-^ position)
      yAxis = normalize (V3 0 0 1 ^-^ (dot (V3 0 0 1) facing *^ facing))
      xAxis = cross yAxis (negate 1 *^ facing)
      area = sx * sy * 1e-6   -- m^2
  in Light position xAxis yAxis facing (sx / 2) (sy / 2) ((power / (pi * area)) *^ colour) True False

-- | The plane z = 0: a glossy surface that mirrors the objects (blurred) and
-- has some matte grey (0..1) that catches light and shadows.
data Floor = Floor { floorMaterial :: Material, floorDiffuse :: !Double }

data Camera = Camera { camPosition, camRight, camUp, camForward :: !V3, camLens :: !Double }

-- | @lookAt position target lens@: a camera with a lens in millimetres on a
-- 36 mm wide sensor.
lookAt :: V3 -> V3 -> Double -> Camera
lookAt position target lens =
  let fwd = normalize (target ^-^ position)
      side = cross fwd (V3 0 0 1)
      right = normalize (if norm side < 1e-9 then V3 1 0 0 else side)   -- looking straight down or up
  in Camera position right (cross right fwd) fwd lens

data Scene = Scene
  { sceneObjects :: [Object]
  , sceneFloor :: Maybe Floor
  , sceneLights :: [Light]
  , sceneWorld :: V3 -> V3      -- ^ radiance from a direction, as surfaces and reflections see it
  , sceneBackdrop :: V3 -> V3   -- ^ what the camera sees where nothing is
  , sceneCamera :: Camera
  , sceneExposure :: !Double
  , sceneOcclusion :: !Double    -- ^ contact shading in creases and under parts, 0 (off) .. 1
  }
