-- | How a screw lift works: 56 seconds, with the machine running.
--
-- The model is CoScad's GT2 screw lift (examples/lift/lift.coscad, from
-- coscad/models/gt2-screw-lift): a platform on three printed lead screws that
-- one belt keeps in step, driven by a small motor. Each moving part is
-- compiled on its own from that file and turned or lifted here by the
-- machine's own ratios, so what moves on screen is what the design does.
--
-- Run from the repository root:
--   cabal run vidmaker-lift -- render lift.mp4
-- `frame` and `frames` need no music or samples, so frames can be rendered on
-- another machine and copied into out/lift-frames before `render`.
module Main (main) where

import Data.List (sortOn)
import System.Environment (getArgs)
import System.Exit (die)
import Vidmaker

-- The model's numbers (lift.coscad), mm.
spacing, driveX, driveY, idlerX, idlerY, seat, driveZ, hub, lead :: Double
spacing = 119                       -- between screw axles
driveX = 90 / pi - 30 / pi          -- the 90-tooth pulley sits in from its corner
driveY = spacing - driveX
idlerX = -23.22
idlerY = 50
seat = 38.5                         -- where the screw pulleys stand
driveZ = 36.7                       -- underside of the drive pulley
hub = 20.1                          -- pulley and collar under each thread
lead = 12                           -- four starts of 3 mm: lift per screw turn

data Parts = Parts { base, motor, shaft, drive, screw, idler, belt, platform :: Mesh }

loadParts :: IO Parts
loadParts = Parts
  <$> part "base" "base |> add (carriage |> rotz 180 |> move ix i_y 0) |> add (nut |> roty 90 |> move (nut_x + 0.25 + nut_t) 0 ax |> rotz 180 |> move ix i_y 0) |> add (tscrew |> roty -90 |> move (x_end + knob_h) 0 ax |> rotz 180 |> move i_x i_y 0)"
  <*> part "motor" "((box 11.8 22.5 28.7 |> move 0 -5.05 18.15) |> add (box 11.8 32.3 2.5 |> move 0 -5.05 20.95)) |> move d_x d_y 0"
  <*> part "shaft" "(zcyl 5.9 4 |> z 34.5) |> cut (box 3 20 6 |> move 6.9 0 34.5)"
  <*> part "drive" "drive"
  <*> part "screw" "screw"
  <*> part "idler" "idler"
  <*> part "belt" "belt"
  <*> part "platform" "platform"
  where part name expr = loadCoscadPart ".vidmaker-cache" "examples/lift/lift.coscad" name expr >>= either die pure

-- | The platform's height above its lowest position: up 18 mm and down again
-- every 8 seconds (half a turn of the motor each way).
liftAt :: Double -> Double
liftAt t = 9 - 9 * cos (2 * pi * t / 8)

scene :: Parts -> Double -> Scene
scene parts t = Scene
  { sceneObjects =
      [ object (plastic (V3 0.20 0.21 0.24) 0.5) (base parts)
      , object (plastic (V3 0.04 0.12 0.55) 0.35) (motor parts)
      , spunAbout driveAngle (V3 driveX driveY 0) (object (metal (V3 0.85 0.62 0.30) 0.3) (shaft parts))
      , spunAbout driveAngle (V3 driveX driveY driveZ) (object (plastic (V3 0.70 0.06 0.05) 0.4) (drive parts))
      , spunAbout idlerAngle (V3 idlerX idlerY seat) (object (plastic (V3 0.04 0.40 0.40) 0.4) (idler parts))
      , object (plastic (V3 0.015 0.015 0.015) 0.7) (belt parts)
      , object (plastic (V3 0.75 0.75 0.75) 0.6) (beltMarks (driveAngle * (90 / pi)))
      , spunAbout 0 (V3 0 0 (seat + hub + lift)) (object (plastic (V3 0.78 0.77 0.72) 0.45) (platform parts)) ]
      ++ [ spunAbout screwAngle (V3 x y seat) (object (plastic (V3 0.90 0.36 0.04) 0.4) (screw parts))
         | (x, y) <- [(0, 0), (spacing, 0), (spacing, spacing)] ]
  , sceneFloor = Just (Floor (gloss 0.35) 0.30)
  , sceneLights =
      [ (areaLight (V3 300 (-330) 420) centre (300, 300) 3.2 (V3 1.0 0.97 0.92)) { lightShadow = True }
      , areaLight (V3 (-380) (-120) 220) centre (300, 300) 0.9 (V3 0.85 0.92 1.0)
      , areaLight (V3 120 460 300) centre (300, 200) 1.3 (V3 1 1 1) ]
  , sceneWorld = studio
  , sceneBackdrop = \(V3 _ _ z) -> (0.5 + 0.5 * z) *^ V3 0.035 0.04 0.05
  , sceneCamera = lookAt (V3 (cam 0) (cam 1) (cam 2)) (V3 (cam 3) (cam 4) (cam 5)) (cam 6)
  , sceneExposure = 1
  , sceneOcclusion = 0.8
  }
  where
    lift = liftAt t
    screwTurns = lift / lead
    screwAngle = deg (screwTurns * 360 + 60)          -- 60: where the threads mesh in the model
    driveAngle = deg (screwTurns * 360 / 3)           -- 90 teeth to 30
    idlerAngle = driveAngle * (90 / pi) / 12          -- belt speed over the idler's 12 mm pitch radius
    centre = V3 55 60 45
    studio (V3 _ _ z) = (0.10 + 0.22 * max 0 z) *^ V3 1 1 1.05
    cam i = eased [(time, values !! i) | (time, values) <- shots] t

-- | The belt's pitch line seen from above: the convex outline round the five
-- pulleys, anticlockwise, as a closed polygon.
beltPath :: [(Double, Double)]
beltPath = hull [ (x + r * cos a, y + r * sin a)
                | (x, y, r) <- [(0, 0, rs), (spacing, 0, rs), (spacing, spacing, rs), (driveX, driveY, 90 / pi + 0.45), (idlerX, idlerY, 12.45)]
                , a <- [0, pi / 90 .. 2 * pi - 0.001] ]
  where
    rs = 30 / pi + 0.45
    hull pts = let sorted = sortOn id pts
                   lower = chain sorted
                   upper = chain (reverse sorted)
               in init lower ++ init upper
    chain = reverse . foldl add []
    add (b : a : rest) c | turn a b c <= 0 = add (a : rest) c
    add acc c = c : acc
    turn (ax, ay) (bx, by) (cx, cy) = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)

-- | Tick marks painted across the belt every 10 mm, moved along it by the
-- given travel in mm: the only way to see a smooth belt run.
beltMarks :: Double -> Mesh
beltMarks travel = fromTriangles (concatMap mark [0 .. 53 :: Int])
  where
    pts = beltPath
    segs = zip pts (drop 1 pts ++ take 1 pts)
    lengths = [sqrt ((bx - ax) ^ (2 :: Int) + (by - ay) ^ (2 :: Int)) | ((ax, ay), (bx, by)) <- segs]
    total = sum lengths
    at d = go (d - total * fromIntegral (floor (d / total) :: Int)) (zip segs lengths)
      where
        go r ((((ax, ay), (bx, by)), l) : more)
          | r <= l || null more = let u = if l == 0 then 0 else r / l
                                      tx = (bx - ax) / max 1e-9 l; ty = (by - ay) / max 1e-9 l
                                  in ((ax + u * (bx - ax), ay + u * (by - ay)), (tx, ty))
          | otherwise = go (r - l) more
        go _ [] = ((0, 0), (1, 0))
    mark i =
      let ((x, y), (tx, ty)) = at (travel + fromIntegral i * total / 54)
          (nx, ny) = (ty, negate tx)                       -- outward, for an anticlockwise path
          corner a b z = V3 (x + a * tx + b * nx) (y + a * ty + b * ny) z
          z0 = 43.5 - 2.4; z1 = 43.5 + 2.4
          p000 = corner (-0.6) (-0.2) z0; p100 = corner 0.6 (-0.2) z0; p110 = corner 0.6 0.35 z0; p010 = corner (-0.6) 0.35 z0
          p001 = corner (-0.6) (-0.2) z1; p101 = corner 0.6 (-0.2) z1; p111 = corner 0.6 0.35 z1; p011 = corner (-0.6) 0.35 z1
          quad a b c d = [(a, b, c), (a, c, d)]
      in concat [ quad p010 p110 p111 p011, quad p100 p000 p001 p101, quad p110 p100 p101 p111
                , quad p000 p010 p011 p001, quad p001 p011 p111 p101, quad p000 p100 p110 p010 ]

-- | Camera keys: (seconds, [position x y z, target x y z, lens mm]). Two keys
-- per shot (a slow drift), with a move between shots.
shots :: [(Double, [Double])]
shots =
  [ (0,    [250, -180, 165,   55, 60, 40,   35])     -- the whole machine
  , (7,    [190, -230, 150,   55, 60, 40,   35])
  , (9,    [-70, 215, 52,     19, 100, 36,  50])     -- the motor and its pulley, under one corner
  , (14,   [-40, 230, 48,     19, 100, 38,  50])
  , (16,   [215, 235, 62,     119, 119, 45, 50])     -- along the belt to a screw's pulley
  , (21,   [250, 150, 60,     119, 119, 45, 50])
  , (23,   [250, -40, 62,     119, 0, 45,   50])
  , (27,   [220, -110, 60,    119, 0, 45,   50])
  , (29,   [205, -95, 112,    119, 0, 78,   70])     -- a thread through the platform
  , (35.5, [185, -120, 118,   119, 0, 78,   70])
  , (37.5, [50, -190, 120,    59.5, 6, 72,  60])     -- a guide rod
  , (43,   [90, -190, 115,    59.5, 6, 72,  60])
  , (45,   [-120, -190, 190,  55, 60, 42,   35])     -- the whole machine again
  , (54,   [240, -190, 160,   55, 60, 42,   35]) ]

main :: IO ()
main = do
  args <- getArgs
  parts <- loadParts
  -- Only `render` mixes in the music; stills and frame ranges don't need it.
  music <- if take 1 args == ["render"]
    then Just <$> (loadMusic "examples/lift/lift.neomusic" >>= either die pure)
    else pure Nothing
  videoMain Video
    { videoFps = 24, videoSeconds = 56, videoSize = (768, 432)
    , videoScene = scene parts, videoMusic = music }
