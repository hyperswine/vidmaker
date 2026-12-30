# vidmaker

Videos from code, in Haskell. A video is a scene as a function of time plus a
score:

- **Geometry** comes from [CoScad](https://github.com/hyperswine/coscad): a
  `.coscad` part is compiled to triangles in memory by its kernel.
- **Pictures** come from a small renderer in this repository: on the GPU
  through Metal (`Vidmaker.Metal`), or on the CPU (`Vidmaker.Render`).
- **Music** comes from [NeoMusic](https://github.com/hyperswine/neomusic): a
  `.neomusic` score is the soundtrack and also the clock, so cuts and camera
  keys can sit exactly on beats.
- **FFmpeg** encodes the frames and the music into an MP4.

No Blender, OpenSCAD or Python is involved. CoScad and NeoMusic are compiled
in from the commits pinned in `cabal.project`, so each video is one program.

## Build and run the examples

Needs GHC 9.8 and cabal 3.10 or newer, a C++ compiler (for CoScad's vendored
kernel), and `ffmpeg` on PATH. Cabal fetches the two pinned repositories itself.
On macOS the Metal renderer is built in; it needs only the Command Line Tools
(the shaders are compiled when a program starts, not at build time).

There are two examples:

- **`vidmaker-screw`**: the M3x8 screw cinematic. 30 seconds, a stainless socket
  head screw over a glossy floor, cut to an orchestral score.
- **`vidmaker-lift`**: how a screw lift works. 56 seconds of CoScad's GT2 screw
  lift running (a motor, a belt, three lead screws and a platform, each part
  moved by the machine's own ratios) with the camera visiting each part.

```sh
cabal build all
export NEOMUSIC_SAMPLES=/path/to/neomusic-samples:/path/to/neomusic/examples/neomusic
cabal run vidmaker-screw -- frame 600 hero.png        # one still
cabal run vidmaker-screw -- render screw.mp4          # all 720 frames, music, encode
```

`vidmaker-lift` takes the same commands. Run from the repository root: the
examples read `examples/`. Their scores
use recorded instruments, so `NEOMUSIC_SAMPLES` must name NeoMusic's sample
library and its SFZ maps (see NeoMusic's README).

Measured on a Mac mini M4 at the default 768x432:
- the first run compiles the meshes (about 75 s for the screw, 15 s for the
  lift) and caches them in `.vidmaker-cache/`; later runs load them at once;
- on the GPU (the default on a Mac) the lift's 1344 frames took 45 s, about
  30 frames a second; at 1920x1080, about 7 frames a second;
- with `--cpu` a frame takes 3 to 5 s on one core, and frames render in
  parallel: 8 lift frames took 10.7 s on all cores (4 fast, 6 slow), about
  1.3 s a frame.

Other commands and options:

```sh
cabal run vidmaker-screw -- frames 1 240 out/frames            # only a range of frames
cabal run vidmaker-screw -- render screw.mp4 --size 1920x1080 --frames out/hd
cabal run vidmaker-screw -- render screw.mp4 +RTS -N4          # use 4 cores (default: all)
cabal run vidmaker-screw -- frame 600 hero.png --cpu           # the reference renderer
```

Frames are drawn on the GPU where there is one (macOS, through Metal), and
otherwise on the CPU. `--cpu` asks for the CPU renderer, which is the
reference: the GPU draws the same picture in single precision (55 to 61 dB PSNR
against it on five test frames of the two examples).

`render` keeps frames that already exist in the frames directory (default
`out/frames`), so an interrupted render resumes, and a range rendered on another
machine can be copied in before encoding. Delete the directory after changing
the scene or the size.

## Narration

`tools/voiceover.sh` adds a spoken narration, mixed with the music:

```sh
tools/voiceover.sh screw.mp4 out/frames/music.wav examples/screw/narration.txt screw-voiceover.mp4
```

- The script is a text file of `START_SECONDS | phrase` lines.
  `tools/narrate.py` speaks each phrase with [Kokoro](https://github.com/thewh1teagle/kokoro-onnx)
  (open weights, Apache 2.0), run through `uv`. Put its two model files
  (`kokoro-v1.0.onnx`, `voices-v1.0.bin`, about 350 MB, from the kokoro-onnx
  releases) in `~/.cache/kokoro`.
- The voice is equalised and compressed, and the music ducks under it. The
  settings (music level, ducking, voice level and style) are environment
  variables, listed at the top of the script.

## Writing a video

```haskell
import System.Exit (die)
import Vidmaker

main :: IO ()
main = do
  part  <- loadCoscad ".vidmaker-cache" "part.coscad" >>= either die pure
  music <- loadMusic "score.neomusic" >>= either die pure
  videoMain Video
    { videoFps = 24, videoSeconds = 30, videoSize = (768, 432)
    , videoMusic = Just music
    , videoScene = \t -> Scene
        { sceneObjects = [spunAbout (deg (12 * t)) (V3 0 0 2) (object (metal (V3 0.7 0.7 0.7) 0.2) part)]
        , sceneFloor = Just (Floor (gloss 0.17) 0.004)
        , sceneLights = [areaLight (V3 30 (-30) 25) (V3 0 0 5) (5, 50) 0.1 (V3 1 1 1)]
        , sceneWorld = const (V3 0.02 0.02 0.03)
        , sceneBackdrop = const zero
        , sceneCamera = lookAt (V3 0 (-40) (spline [(0, 5), (beatTime music 16, 20)] t)) (V3 0 0 5) 50
        , sceneExposure = 1, sceneOcclusion = 0 } }
```

`examples/screw/Main.hs` is the full example.

| Module | Contents |
|---|---|
| `Vidmaker.Vec` | 3-vectors. Lengths are millimetres, z is up |
| `Vidmaker.Curve` | values over seconds: `spline` (Catmull-Rom keys), `eased` (rest at each key), `linear`, `ramp`, `smoothstep` |
| `Vidmaker.Mesh` | `loadCoscad` (compile and cache a part), `loadCoscadPart` (one piece of a larger model, by replacing its `main`), smoothed normals with creases kept sharp |
| `Vidmaker.Scene` | `Object`, `Material` (`metal`, `plastic`, `gloss`), `areaLight` (watts, as Blender), `Floor`, `lookAt`, `Scene` |
| `Vidmaker.Render` | `renderScene`: a scene to an image, on the CPU |
| `Vidmaker.Metal` | `newGpu`, `renderSceneGpu`: the same image from the GPU (macOS) |
| `Vidmaker.Music` | `loadMusic`, `beatTime` (seconds at a written beat), `writeMusic` |
| `Vidmaker.Video` | `Video`, `Renderer` (`Cpu` or `Metal gpu`), `renderFrames` (parallel, resumable), `encode`, `videoMain` (the command line) |

## The renderer

A rasterizer, not a path tracer:

- visibility by z-buffer, 2x2 supersampled;
- surfaces are a matte colour under anisotropic GGX microfacets with Blender's
  roughness and anisotropy mappings, Smith shadowing and Schlick Fresnel;
- each rectangular area light is integrated over its area (16 jittered points),
  and the world is sampled along the reflection lobe;
- an optional fine bump, fixed to the object, gives a machined finish;
- lights marked `lightShadow` cast shadows (a 1024 x 1024 shadow map each,
  softened over nine texels);
- `sceneOcclusion` darkens creases and the ground under parts, from the
  visible depth around each point;
- the floor mirrors a second, flipped pass of the objects, blurred;
- a filmic tone map (ACES fit) and sRGB.

Not modelled yet: objects reflecting each other, depth of field, motion blur,
textures and transparent materials. Shadows come from each light's centre, so
they don't widen with a large light as real ones do. Renders are
deterministic.

The Metal renderer (`cbits/shade.metal`, driven by `cbits/vidmaker_metal.m`)
runs the same steps as fragment shaders: shadow maps, the visible surface per
subpixel, the mirrored objects, then one shading pass. What a scene gives as
Haskell functions is tabulated for it each frame: the world and the backdrop
over 128 x 256 directions (so a backdrop with fine detail is softened), and
each object's local position and highlight direction at its vertices. It
takes at most four shadow-casting lights.

## Limits

- **Beat times need the score's samples.** NeoMusic loads a score's recordings
  with it, so a video that places keys with `beatTime` (the screw) needs
  `NEOMUSIC_SAMPLES` even for `frames`. A video timed in seconds can load its
  music only for `render` (the lift does), and then its frames can be rendered
  on a machine without the samples.
- **Scenes are Haskell values.** There is no `.vid` text format yet.
- **The mesh cache** stores raw doubles in the machine's byte order: don't
  share `.vidmaker-cache/` between different architectures.
- **CoScad's modules used here are not a promised API.** That is why it is
  pinned by commit; moving the pin may need changes in `Vidmaker.Mesh`.

The approach was first worked out in Playground's
`high-level-stuff/screw-cinematic` (a Blender version, then `native/`).

## Scripting

Scripts around this project (build, test, release and other tooling) are written in [Sol](https://github.com/hyperswine/fprisc), the scripting language of the FP-RISC toolchain, and run with `sol script.sol`. Write new scripts in Sol only: no new Bash or Python scripts. Bash and Python scripts already here stay until they are ported. This is about tooling scripts, not programs written in those languages.
