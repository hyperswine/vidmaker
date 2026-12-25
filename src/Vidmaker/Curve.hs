-- | Values over time: keyframes and easings. Time is in seconds.
module Vidmaker.Curve (spline, linear, eased, smoothstep, ramp) where

-- | Catmull-Rom through @(time, value)@ keys, sorted by time: smooth through
-- every key without stopping at it. Held flat before the first and after the
-- last key.
spline :: [(Double, Double)] -> Double -> Double
spline keys t = go Nothing keys
  where
    go before (k0 : k1 : rest)
      | t <= fst k1 || null rest =
          let u = max 0 (min 1 ((t - fst k0) / (fst k1 - fst k0)))
              p0 = maybe (snd k0) snd before
              p3 = case rest of (k2 : _) -> snd k2; [] -> snd k1
          in catmull p0 (snd k0) (snd k1) p3 u
      | otherwise = go (Just k0) (k1 : rest)
    go _ [k] = snd k
    go _ [] = 0
    catmull p0 p1 p2 p3 u = 0.5 * (2 * p1 + (p2 - p0) * u + (2 * p0 - 5 * p1 + 4 * p2 - p3) * u * u
                                   + (3 * p1 - p0 - 3 * p2 + p3) * u * u * u)

-- | Straight lines between keys, held flat outside them.
linear :: [(Double, Double)] -> Double -> Double
linear keys t = case keys of
  [] -> 0
  (t0, v0) : _ | t <= t0 -> v0
  _ -> go keys
  where
    go ((t0, v0) : more@((t1, v1) : _))
      | t <= t1 = v0 + (v1 - v0) * (t - t0) / (t1 - t0)
      | otherwise = go more
    go [(_, v)] = v
    go [] = 0

-- | 0 before @a@, 1 after @b@, eased in between.
smoothstep :: Double -> Double -> Double -> Double
smoothstep a b t = let u = max 0 (min 1 ((t - a) / (b - a))) in u * u * (3 - 2 * u)

-- | From @v0@ at time @a@ to @v1@ at time @b@, eased, held outside.
ramp :: (Double, Double) -> (Double, Double) -> Double -> Double
ramp (a, v0) (b, v1) t = v0 + (v1 - v0) * smoothstep a b t

-- | Between keys, ease out of one and into the next (no overshoot): a move
-- that comes to rest at every key. Held flat outside the keys.
eased :: [(Double, Double)] -> Double -> Double
eased keys t = case keys of
  [] -> 0
  (t0, v0) : _ | t <= t0 -> v0
  _ -> go keys
  where
    go ((t0, v0) : more@((t1, v1) : _))
      | t <= t1 = v0 + (v1 - v0) * smoothstep t0 t1 t
      | otherwise = go more
    go [(_, v)] = v
    go [] = 0
