-- | A NeoMusic score as a video's soundtrack and clock.
module Vidmaker.Music (Music, loadMusic, writeMusic, beatTime, musicSeconds) where

import qualified NeoMusic.Audio as A
import NeoMusic.Language (Document (..), loadDocument)
import NeoMusic.Score (Performance (..), performed, render, timeMap, writeAudio)
import System.Environment (lookupEnv)

newtype Music = Music Document

-- | Read a @.neomusic@ score. Recorded instruments are found next to the
-- score, then in the colon-separated directories of @NEOMUSIC_SAMPLES@.
loadMusic :: FilePath -> IO (Either String Music)
loadMusic path = do
  dirs <- maybe [] (splitOn ':') <$> lookupEnv "NEOMUSIC_SAMPLES"
  fmap Music <$> loadDocument dirs path
  where
    splitOn c s = case break (== c) s of
      (a, _ : rest) -> a : splitOn c rest
      (a, []) -> [a]

-- | Render the score to a WAV file (its length plus the master's tail).
writeMusic :: FilePath -> Music -> IO ()
writeMusic path (Music doc) = writeAudio path (performance doc) (score doc)

-- | When a written beat sounds, in seconds from the start, through the
-- score's tempo changes: put a cut or a keyframe exactly on the music.
beatTime :: Music -> Rational -> Double
beatTime (Music doc) beat = performed (timeMap (score doc)) beat * 60 / bpm (performance doc)

-- | The score's length in seconds, without the reverb tail.
musicSeconds :: Music -> Either String Double
musicSeconds (Music doc) = A.seconds <$> render (performance doc) (score doc)
