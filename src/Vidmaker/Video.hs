-- | A video: a scene for every moment, a size, and a soundtrack.
module Vidmaker.Video
  ( Video (..), Renderer (..), frameCount, writeFrame, renderFrames, encode, videoMain
  ) where

import Codec.Picture (writePng)
import Control.Concurrent (forkIO, getNumCapabilities)
import Control.Concurrent.MVar
import Control.Exception (SomeException, try)
import Control.Monad (replicateM_, when)
import System.Directory (createDirectoryIfMissing, doesFileExist, findExecutable, renameFile)
import System.Environment (getArgs, getProgName)
import System.Exit (die)
import System.FilePath ((</>))
import System.IO (hPutStrLn, stderr)
import System.Process (callProcess)
import Text.Printf (printf)
import Text.Read (readMaybe)
import Vidmaker.Music (Music, writeMusic)
import Vidmaker.Metal (Gpu, newGpu, renderSceneGpu)
import Vidmaker.Render (renderScene)
import Vidmaker.Scene (Scene)

data Video = Video
  { videoFps :: Int
  , videoSeconds :: Double
  , videoSize :: (Int, Int)            -- ^ default width and height
  , videoScene :: Double -> Scene      -- ^ the scene at a time in seconds
  , videoMusic :: Maybe Music
  }

frameCount :: Video -> Int
frameCount v = round (videoSeconds v * fromIntegral (videoFps v))

-- | What draws the frames: the reference renderer on the CPU, or the same
-- picture from the GPU.
data Renderer = Cpu | Metal Gpu

-- | Frame @n@ (from 1) shows the scene at time @(n - 1) / fps@.
writeFrame :: Renderer -> Video -> (Int, Int) -> Int -> FilePath -> IO ()
writeFrame renderer v (w, h) n path = do
  let scene = videoScene v (fromIntegral (n - 1) / fromIntegral (videoFps v))
  image <- case renderer of
    Cpu -> pure (renderScene w h scene)
    Metal gpu -> renderSceneGpu gpu w h scene
  writePng path image

framePath :: FilePath -> Int -> FilePath
framePath dir n = dir </> printf "frame_%04d.png" n

-- | Render frames @from..to@ into @dir/frame_NNNN.png@, several at a time
-- (one per capability: run with @+RTS -N@). Frames already there are kept, so
-- an interrupted render resumes, and ranges can be split across machines.
renderFrames :: Renderer -> Video -> (Int, Int) -> (Int, Int) -> FilePath -> IO ()
renderFrames renderer v size (from, to) dir = do
  createDirectoryIfMissing True dir
  jobs <- getNumCapabilities
  queue <- newMVar [from .. to]
  done <- newEmptyMVar
  failed <- newMVar (Nothing :: Maybe String)
  count <- newMVar (0 :: Int)
  let total = to - from + 1
      worker = do
        next <- modifyMVar queue (\q -> pure (drop 1 q, take 1 q))
        case next of
          [] -> putMVar done ()
          n : _ -> do
            exists <- doesFileExist (framePath dir n)
            result <- if exists then pure (Right ())
                      else try (writeFrame renderer v size n (framePath dir n ++ ".tmp.png") >> renameDone n)
            case result of
              Left e -> modifyMVar_ failed (const (pure (Just ("frame " ++ show n ++ ": " ++ show (e :: SomeException))))) >> putMVar done ()
              Right () -> do
                k <- modifyMVar count (\c -> pure (c + 1, c + 1))
                when (k `mod` 24 == 0 || k == total) (hPutStrLn stderr (printf "rendered %d/%d frames" k total))
                worker
      renameDone n = renameFile (framePath dir n ++ ".tmp.png") (framePath dir n)
  replicateM_ jobs (forkIO worker)
  replicateM_ jobs (takeMVar done)
  readMVar failed >>= maybe (pure ()) die

-- | Encode @dir@'s frames, with the music if there is one, to an H.264 MP4
-- of exactly the video's length. Needs @ffmpeg@ on PATH.
encode :: Video -> FilePath -> FilePath -> IO ()
encode v dir out = do
  ffmpeg <- findExecutable "ffmpeg" >>= maybe (die "encoding needs ffmpeg on PATH") pure
  let n = frameCount v
  missing <- filter (not . snd) <$> mapM (\i -> (,) i <$> doesFileExist (framePath dir i)) [1 .. n]
  case missing of
    (first, _) : _ -> die (printf "%d of %d frames are missing in %s (first: %d)" (length missing) n dir first)
    [] -> pure ()
  let wav = dir </> "music.wav"
      seconds = show (videoSeconds v)
      fadeOut = printf "afade=t=in:d=0.05,afade=t=out:st=%.3f:d=0.6" (videoSeconds v - 0.6) :: String
      video = ["-framerate", show (videoFps v), "-i", dir </> "frame_%04d.png"]
      common = ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "16", "-t", seconds, out]
  case videoMusic v of
    Nothing -> callProcess ffmpeg (["-v", "error", "-y"] ++ video ++ common)
    Just music -> do
      writeMusic wav music
      callProcess ffmpeg (["-v", "error", "-y"] ++ video ++ ["-i", wav, "-map", "0:v", "-map", "1:a", "-c:a", "aac", "-b:a", "192k", "-af", fadeOut] ++ common)

-- | A command line for a video:
--
-- > PROG render OUT.mp4 [--size WxH] [--frames DIR]     frames, music, encode
-- > PROG frames FROM TO DIR [--size WxH]                 only a range of frames
-- > PROG frame N OUT.png [--size WxH]                    one still
--
-- Frames are drawn on the GPU where there is one; @--cpu@ uses the reference renderer.
videoMain :: Video -> IO ()
videoMain v = do
  args <- getArgs
  let cpu = "--cpu" `elem` args
      (size, rest) = option "--size" (filter (/= "--cpu") args)
      (dir, rest') = option "--frames" rest
      -- The GPU unless --cpu asks for the reference renderer or there is none.
      renderer = if cpu then pure Cpu else newGpu >>= either (\why -> hPutStrLn stderr ("rendering on the CPU: " ++ why) >> pure Cpu) (pure . Metal)
  dims <- case size of
    Nothing -> pure (videoSize v)
    Just s -> maybe (die "--size takes WIDTHxHEIGHT, both even") pure (parseSize s)
  case rest' of
    ["render", out] -> do
      let frames = maybe "out/frames" id dir
      r <- renderer
      renderFrames r v dims (1, frameCount v) frames
      encode v frames out
      putStrLn ("wrote " ++ out)
    ["frames", a, b, d] | Just from <- readMaybe a, Just to <- readMaybe b, from >= 1, to <= frameCount v, from <= to ->
      renderer >>= \r -> renderFrames r v dims (from, to) d
    ["frame", a, out] | Just n <- readMaybe a, n >= 1, n <= frameCount v -> renderer >>= \r -> writeFrame r v dims n out >> putStrLn ("wrote " ++ out)
    _ -> do
      name <- getProgName
      die (unlines [ "usage: " ++ name ++ " render OUT.mp4 [--size WxH] [--frames DIR] [--cpu]"
                   , "       " ++ name ++ " frames FROM TO DIR [--size WxH] [--cpu]"
                   , "       " ++ name ++ " frame N OUT.png [--size WxH] [--cpu]"
                   , "frames are drawn on the GPU (Metal) where there is one; --cpu uses the reference renderer"
                   , printf "frames are 1..%d" (frameCount v) ])
  where
    option name xs = case break (== name) xs of
      (before, _ : value : after) -> (Just value, before ++ after)
      _ -> (Nothing, xs)
    parseSize s = case break (== 'x') s of
      (a, _ : b) | Just w <- readMaybe a, Just h <- readMaybe b, w > 0, h > 0, even w, even h -> Just (w, h)
      _ -> Nothing
