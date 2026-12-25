-- | The M3x8 screw cinematic: 30 seconds, cut to its score.
--
-- The screw is examples/screw/screw.coscad, the soundtrack
-- examples/screw/screw-rise.neomusic (96 BPM, 48 beats). Camera keys sit on
-- the score's beats, so the pull-back to the whole screw starts on beat 32,
-- where the music turns to D major.
--
-- Run from the repository root:
--   cabal run vidmaker-screw -- render screw.mp4
module Main (main) where

import System.Exit (die)
import Vidmaker

-- | The gap between the screw's tip and the floor, mm.
hover :: Double
hover = 2.5

stainless :: Material
stainless = (metal (V3 0.70 0.69 0.67) 0.2) { matAnisotropy = 0.35, matBump = 0.03 }

-- | A dark studio gradient: black below the horizon, a faint blue-grey above.
studio :: V3 -> V3
studio (V3 _ _ z)
  | u <= 0.40 = zero
  | u <= 0.55 = ((u - 0.40) / 0.15) *^ V3 0.012 0.014 0.018
  | otherwise = V3 0.012 0.014 0.018 ^+^ (((u - 0.55) / 0.45) *^ V3 0.088 0.096 0.112)
  where u = (z + 1) / 2

scene :: Music -> Mesh -> Double -> Scene
scene music screw t = Scene
  { sceneObjects = [spunAbout (deg (150 * t / 30)) (V3 0 0 hover) (object stainless screw)]
  , sceneFloor = Just (Floor (gloss 0.17) 0.004)
  , sceneLights = lights
  , sceneWorld = \d -> ramp (2.5, 0) (5.5, 1) t *^ studio d
  , sceneCamera = lookAt (rotZ (deg (key orbit)) (V3 0 (negate (key radius)) (key height))) (V3 0 0 (key focus)) 50
  , sceneBackdrop = const zero
  , sceneExposure = 1
  , sceneOcclusion = 0
  }
  where
    beat = beatTime music
    -- Camera keys on beats: (beat, orbit degrees, radius, height, focus height).
    keys =
      [ (0, -25, 9.0, hover + 0.6, hover + 1.6)       -- macro on the thread point
      , (12, 10, 8.5, hover + 6.0, hover + 5.5)       -- strings enter: glide up the threads
      , (24, 70, 10.0, hover + 11.5, hover + 9.4)     -- ignition: the knurled head
      , (32, 130, 5.0, hover + 22.0, hover + 11.0)    -- the reveal: out of the hex socket...
      , (40, 200, 45.0, hover + 14.0, hover + 5.5)    -- ...to the whole screw
      , (48, 215, 42.0, hover + 12.0, hover + 5.5) ]
    key field = spline [(beat b, field k) | k@(b, _, _, _, _) <- keys] t
    orbit (_, x, _, _, _) = x; radius (_, _, x, _, _) = x; height (_, _, _, x, _) = x; focus (_, _, _, _, x) = x
    -- The light rig turns against the camera so highlights sweep the threads;
    -- lights fade up from black: rim, then key, then the soft fill and top.
    rig = deg (ramp (0, 20) (30, -40) t)
    target = V3 0 0 (hover + 5.5)
    light from to position size watts colour =
      areaLight (rotZ rig position) target size (watts * ramp (from, 0) (to, 1) t) colour
    lights =
      [ light 0 1.7 (V3 26 34 18) (4, 60) 0.16 (V3 0.75 0.86 1.0)
      , light 1 3.5 (V3 (-32) (-24) 22) (5, 55) 0.10 (V3 1.0 0.96 0.9)
      , (light 2.5 5 (V3 38 (-26) 6) (50, 50) 0.02 (V3 1 1 1)) { lightFloor = False }
      , (light 2.5 5 (V3 (-8) 18 60) (40, 40) 0.03 (V3 1 1 1)) { lightFloor = False } ]

main :: IO ()
main = do
  screw <- loadCoscad ".vidmaker-cache" "examples/screw/screw.coscad" >>= either die pure
  music <- loadMusic "examples/screw/screw-rise.neomusic" >>= either die pure
  videoMain Video
    { videoFps = 24, videoSeconds = 30, videoSize = (768, 432)
    , videoScene = scene music screw, videoMusic = Just music }
