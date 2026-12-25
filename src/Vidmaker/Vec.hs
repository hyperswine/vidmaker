-- | Strict 3-vectors. Scene lengths are millimetres; z is up.
module Vidmaker.Vec
  ( V3 (..), (^+^), (^-^), (*^), mulV, dot, cross, normalize, norm, rotZ, flipZ, deg, zero, vsum
  ) where

import Data.List (foldl')

data V3 = V3 !Double !Double !Double deriving (Eq, Show)

infixl 6 ^+^, ^-^
infixl 7 *^

(^+^), (^-^), mulV, cross :: V3 -> V3 -> V3
V3 a b c ^+^ V3 x y z = V3 (a + x) (b + y) (c + z)
V3 a b c ^-^ V3 x y z = V3 (a - x) (b - y) (c - z)
mulV (V3 a b c) (V3 x y z) = V3 (a * x) (b * y) (c * z)
cross (V3 a b c) (V3 x y z) = V3 (b * z - c * y) (c * x - a * z) (a * y - b * x)

(*^) :: Double -> V3 -> V3
k *^ V3 x y z = V3 (k * x) (k * y) (k * z)

dot :: V3 -> V3 -> Double
dot (V3 a b c) (V3 x y z) = a * x + b * y + c * z

norm :: V3 -> Double
norm v = sqrt (dot v v)

normalize :: V3 -> V3
normalize v = let l = norm v in if l == 0 then v else (1 / l) *^ v

-- | Rotate about +z by an angle in radians.
rotZ :: Double -> V3 -> V3
rotZ a (V3 x y z) = V3 (c * x - s * y) (s * x + c * y) z where c = cos a; s = sin a

flipZ :: V3 -> V3
flipZ (V3 x y z) = V3 x y (negate z)

-- | Degrees to radians.
deg :: Double -> Double
deg d = d * pi / 180

zero :: V3
zero = V3 0 0 0

vsum :: [V3] -> V3
vsum = foldl' (^+^) zero
