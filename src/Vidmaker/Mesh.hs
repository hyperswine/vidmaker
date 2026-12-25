-- | Triangle meshes with smoothed normals, compiled from CoScad sources.
module Vidmaker.Mesh
  ( Tri (..), Mesh, loadCoscad, compileCoscad, fromTriangles, triangleCount, transform
  ) where

import Control.Exception (IOException, try)
import Control.Monad (when)
import Coscad.Backend (nativeCSGMesh)
import Coscad.Parser (parseProgramNamed)
import Data.Bits (xor)
import qualified Data.ByteString as B
import qualified Data.ByteString.Builder as BB
import qualified Data.ByteString.Builder.Extra as BE
import qualified Data.ByteString.Lazy as BL
import qualified Data.ByteString.Unsafe as BU
import qualified Data.Map.Strict as Map
import qualified Data.Vector as V
import Data.Word (Word64)
import Foreign.Ptr (castPtr)
import Foreign.Storable (peekElemOff)
import Numeric (showHex)
import System.Directory (createDirectoryIfMissing, doesFileExist, renameFile)
import System.FilePath ((</>), takeBaseName)
import Vidmaker.Vec

-- | Three corners and a smoothed normal at each.
data Tri = Tri !V3 !V3 !V3 !V3 !V3 !V3

type Mesh = V.Vector Tri

triangleCount :: Mesh -> Int
triangleCount = V.length

-- | Move a mesh: one function for points, one for directions (normals).
transform :: (V3 -> V3) -> (V3 -> V3) -> Mesh -> Mesh
transform p n = V.map (\(Tri a b c na nb nc) -> Tri (p a) (p b) (p c) (n na) (n nb) (n nc))

-- | Smooth normals: each corner averages the faces at that vertex that bend
-- less than 40 degrees from its own face, so creases (thread crests, knurls)
-- stay crisp while curved surfaces shade smoothly.
fromTriangles :: [(V3, V3, V3)] -> Mesh
fromTriangles faces = V.fromList (zipWith corner [0 ..] faces)
  where
    faceNormal (a, b, c) = normalize (cross (b ^-^ a) (c ^-^ a))
    normals = V.fromList (map faceNormal faces)
    key (V3 x y z) = (round (x * 1e4), round (y * 1e4), round (z * 1e4)) :: (Int, Int, Int)
    neighbours = Map.fromListWith (++) [(key p, [i]) | (i, (a, b, c)) <- zip [0 :: Int ..] faces, p <- [a, b, c]]
    limit = cos (deg 40)
    at i p = let n = normals V.! i
                 near = [m | j <- Map.findWithDefault [] (key p) neighbours, let m = normals V.! j, dot m n > limit]
             in normalize (vsum near)
    corner i (a, b, c) = Tri a b c (at i a) (at i b) (at i c)

-- | Compile a @.coscad@ part to triangles with CoScad's kernel (no files written).
compileCoscad :: FilePath -> IO (Either String [(V3, V3, V3)])
compileCoscad path = do
  source <- try (readFile path) :: IO (Either IOException String)
  case source of
    Left e -> pure (Left (path ++ ": " ++ show e))
    Right text -> case parseProgramNamed path text of
      Left err -> pure (Left err)
      Right (_, shape) -> fmap (map tri) <$> nativeCSGMesh shape
  where
    tri (a, b, c) = (v a, v b, v c)
    v (x, y, z) = V3 x y z

-- | 'compileCoscad' with smoothed normals, cached in @cacheDir@ under a hash
-- of the source text: booleans can take a minute, a cached mesh loads at once.
-- The cache stores raw doubles in this machine's byte order.
loadCoscad :: FilePath -> FilePath -> IO (Either String Mesh)
loadCoscad cacheDir path = do
  source <- try (B.readFile path) :: IO (Either IOException B.ByteString)
  case source of
    Left e -> pure (Left (path ++ ": " ++ show e))
    Right bytes -> do
      let cached = cacheDir </> (takeBaseName path ++ "-" ++ showHex (fnv bytes) "" ++ ".tris")
      hit <- doesFileExist cached
      if hit then Right . fromTriangles <$> readTriangles cached else do
        compiled <- compileCoscad path
        case compiled of
          Left err -> pure (Left err)
          Right faces -> do
            createDirectoryIfMissing True cacheDir
            BL.writeFile (cached ++ ".tmp") (BB.toLazyByteString (foldMap put faces))
            renameFile (cached ++ ".tmp") cached
            pure (Right (fromTriangles faces))
  where
    fnv = B.foldl' (\h b -> (h `xor` fromIntegral b) * 1099511628211) (14695981039346656037 :: Word64)
    put (a, b, c) = foldMap (\(V3 x y z) -> BE.doubleHost x <> BE.doubleHost y <> BE.doubleHost z) [a, b, c]

readTriangles :: FilePath -> IO [(V3, V3, V3)]
readTriangles path = do
  bytes <- B.readFile path
  let count = B.length bytes `div` 72
  when (B.length bytes /= count * 72) (ioError (userError (path ++ ": damaged mesh cache; delete it")))
  BU.unsafeUseAsCString bytes $ \ptr -> do
    let at i = peekElemOff (castPtr ptr) i :: IO Double
        vec i = V3 <$> at i <*> at (i + 1) <*> at (i + 2)
    mapM (\t -> (,,) <$> vec (t * 9) <*> vec (t * 9 + 3) <*> vec (t * 9 + 6)) [0 .. count - 1]
