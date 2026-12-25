# vidmaker architecture review

Kind: review, no code changed. The review was run on vidmaker `main` at
`39c81dd` ("Fetch CoScad and NeoMusic over HTTPS so anyone can build",
25 December 2026, 6:34 PM AEDT). `origin/main` is now `279cec8` ("Screw
voiceover: make the close-microphone voice the default", 25 December 2026,
6:59 PM AEDT). Between the two, `main` gained only two files,
`examples/screw/narrate.py` (`c6d1081`) and `examples/screw/voiceover.sh`
(`c6d1081`, changed by `279cec8`). No file under `src/`, and none of
`README.md`, `cabal.project`, `vidmaker.cabal`, `.gitignore`,
`examples/screw/Main.hs`, `examples/screw/screw.coscad` or
`examples/screw/screw-rise.neomusic`, changed. The earlier probes were rerun
on `279cec8` and gave the same results as on `39c81dd`, so the later commits
do not change any finding in §5. The voiceover scripts are covered in §6.
Line numbers refer to `279cec8`.

This page writes up the review that was summarised in chat on 25 December 2026.

## 1. Scope and method

The question was how vidmaker is built, and what obvious issues it has so far:

- What are the pieces, and how is a video described?
- How do geometry (CoScad), rendering and sound (NeoMusic) fit together?
- What is the data flow from source files to the output video?
- Where are the module boundaries, and how are the build, the command line,
  tests, CI and docs set up?
- Are there bugs, missing pieces, inconsistencies between docs and code,
  fragile spots, or platform assumptions?

What was done:

- **Read** every file in the repository: the seven library modules,
  `src/Vidmaker.hs`, `examples/screw/Main.hs`, the screw part and score,
  `README.md`, `cabal.project`, `vidmaker.cabal` and `.gitignore`, and later
  the two voiceover scripts.
- **Read** the parts of the pinned CoScad (`050b255`, version 2.0.1.0) and
  NeoMusic (`814eb85`, version 1.0.4.0) that vidmaker calls, to check what
  those calls do.
- **Built** the library and `vidmaker-screw` with GHC 9.8.4 and cabal-install
  3.16.1.0 on Linux x86-64.
- **Ran** the example program, and small probe programs linked against the
  built library, for the cases the example could not reach. The probes are
  not committed.

## 2. Verdict

vidmaker is a small, clean library with clear module boundaries, and the
example builds and renders. The design is easy to follow: a video is a scene
as a function of time plus an optional score, and each stage (mesh, scene,
render, frames, encode) is one module.

The obvious issues so far are about robustness and setup rather than the
overall shape:

- The example loads the mesh and the score before it looks at its arguments,
  so even a usage error fails when the score's samples are missing (§5.1).
- The mesh cache accepts a truncated file without complaint when the
  remaining length is a multiple of 72 bytes, and its key does not include
  the CoScad revision or the smoothing code (§5.2, §5.3).
- A camera looking straight up or down, and a light aimed straight down,
  lose their orientation (§5.4).
- There are no tests, no CI and no licence file (§5.6).

The voiceover scripts sit beside the library as a post-processing step for
the screw example. They add a Python and Kokoro dependency that the README
still says is not involved (§6).

## 3. Architecture

### 3.1 What a video is

A video is a Haskell value, the `Video` record in `src/Vidmaker/Video.hs`:

- `videoFps`, `videoSeconds` and `videoSize` (the default width and height);
- `videoScene :: Double -> Scene`, the scene at a time in seconds;
- `videoMusic :: Maybe Music`.

There is no text format for scenes; the README lists "Scenes are Haskell
values" under Limits. Each video is therefore its own program. The repository
has one, `vidmaker-screw`, whose `main` is `examples/screw/Main.hs`.

`src/Vidmaker.hs` re-exports all seven modules, so a video program imports
`Vidmaker` only.

### 3.2 Geometry: `Vidmaker.Mesh`

- `compileCoscad` reads a `.coscad` file, parses it with CoScad's
  `Coscad.Parser.parseProgramNamed`, and gets triangles in memory from
  `Coscad.Backend.nativeCSGMesh`. Errors come back as `Left`.
- `fromTriangles` builds smoothed corner normals. Each corner averages the
  face normals at that vertex that bend less than 40 degrees from its own
  face, so creases stay sharp.
- `loadCoscad` is `compileCoscad` with smoothing, cached in a cache
  directory. The cache file name is the source's base name plus an FNV-1a
  hash of the source bytes, with the extension `.tris`. The file holds raw
  host-order doubles, nine per triangle (three corners). A cache miss writes
  `<name>.tmp` and renames it into place.
- `transform` moves a mesh with one function for points and one for
  directions.

The README notes that the CoScad modules used here are not a promised API,
which is why CoScad is pinned by commit.

### 3.3 Scene: `Vidmaker.Scene`, `Vidmaker.Vec`, `Vidmaker.Curve`

- `Vidmaker.Vec` has strict 3-vectors. Lengths are millimetres and z is up.
- `Vidmaker.Curve` has `spline` (Catmull-Rom through keys), `linear`,
  `smoothstep` and `ramp`, all over seconds.
- A `Scene` holds `sceneObjects`, an optional `sceneFloor` (the plane
  z = 0), `sceneLights`, `sceneWorld` (radiance from a direction),
  `sceneCamera` and `sceneExposure`.
- An `Object` is a mesh in world space with a `Material`, plus
  `objLocal` and `objWorldDir`, which map between world and object frames
  so the bump and the tangent field move with the object, and `objTangent`.
  `object` places a mesh where it is. `spunAbout` turns an object about z
  and then moves it; it is the only object transform.
- `areaLight` builds a rectangular area light aimed at a target, with power
  in watts as in Blender. `lightFloor` can keep a light off the floor.
- `lookAt` builds a camera from a position, a target and a lens in
  millimetres on a 36 mm wide sensor.

### 3.4 Sound: `Vidmaker.Music`

- `loadMusic` calls NeoMusic's `loadDocument`, searching for recordings next
  to the score and then in the colon-separated directories of
  `NEOMUSIC_SAMPLES`.
- `beatTime` gives the seconds at which a written beat sounds, through the
  score's tempo changes. It computes
  `performed (timeMap (score doc)) beat * 60 / bpm (performance doc)`, the
  same expression NeoMusic's own `beatSeconds` uses. This is how camera keys
  sit on beats.
- `writeMusic` writes the score to a WAV file with NeoMusic's `writeAudio`.
- `musicSeconds` gives the score's length without the reverb tail.

Because NeoMusic loads a score's recordings with the score, loading the
music needs the samples even when only frames are rendered. The README says
this under Limits.

### 3.5 Rendering: `Vidmaker.Render`

`renderScene w h scene` returns an image:

- Visibility comes from a z-buffer at 2x2 supersampling, with
  perspective-correct barycentrics (`rasterize`).
- Each visible point is lit with anisotropic GGX microfacets, each area
  light sampled at 4x4 jittered points, and the world sampled along the
  reflection lobe. An optional bump fixed to the object gives a machined
  finish.
- The floor mirrors a second pass of the objects flipped through z = 0,
  blurred over a 5x5 grid of samples two pixels apart, and adds a small
  diffuse term for pools of light.
- The result is averaged down from the supersampled image, tone mapped with
  an ACES fit and encoded as sRGB.

The README lists what is not modelled: objects shadowing or reflecting each
other, depth of field, motion blur, textures, and transparent or diffuse
materials.

### 3.6 Output: `Vidmaker.Video`

- `frameCount` is `round (videoSeconds * fps)`. Frame `n` (from 1) shows
  the scene at `(n - 1) / fps`.
- `writeFrame` renders one frame and writes it as a PNG.
- `renderFrames` renders a range into `dir/frame_%04d.png`. It starts one
  worker per capability (`getNumCapabilities`), each taking the next frame
  from a shared queue. A frame is written to `frame_NNNN.png.tmp.png` and
  renamed. Frames that already exist are kept, so an interrupted render
  resumes. The first failure is recorded and reported with `die` after the
  workers finish.
- `encode` checks that `ffmpeg` is on PATH and that frames 1 to
  `frameCount` exist. It writes `music.wav` into the frames directory when
  there is music, and calls `ffmpeg` for H.264 (`libx264`, `yuv420p`,
  `crf 16`) with AAC at 192k, fades on the audio, and `-t` set to the
  video's length.
- `videoMain` is the command line: `render OUT.mp4`, `frames FROM TO DIR`
  and `frame N OUT.png`, with `--size WxH` and `--frames DIR`. `--size`
  requires even width and height.

### 3.7 Data flow

1. `examples/screw/screw.coscad` goes through `loadCoscad` to a mesh, from
   the cache if it is there.
2. `examples/screw/screw-rise.neomusic` goes through `loadMusic` to
   `Music`, which supplies `beatTime` for the camera keys and, at encode
   time, `music.wav`.
3. `scene music screw` in `Main.hs` is the `videoScene` function.
4. `renderFrames` calls `renderScene` for each frame and writes PNGs.
5. `encode` combines the PNGs and `music.wav` with FFmpeg into an MP4.

Since `c6d1081`, `examples/screw/voiceover.sh` can take that MP4 and
`music.wav` and produce a second MP4 with narration (§6).

### 3.8 Build, pins, tests, CI and docs

- `cabal.project` builds with cabal-install 3.10 or newer and GHC 9.8, and
  pulls CoScad and NeoMusic as `source-repository-package` entries pinned to
  full commit hashes, over HTTPS since `39c81dd`. A comment shows how to use
  local checkouts instead.
- `vidmaker.cabal` defines the library and the `vidmaker-screw` executable.
  The executable is built with `-threaded -rtsopts "-with-rtsopts=-N"`.
- There is no test suite in `vidmaker.cabal`, no `.github/` directory, and
  GitHub reports 0 workflow runs for the repository.
- There is no LICENSE file, and GitHub reports no licence for the
  repository.
- `README.md` covers building and running the example, writing a video, a
  module table, the renderer and the limits.

## 4. The example

`examples/screw/Main.hs` is the M3x8 screw cinematic: 30 seconds at 24 fps,
768x432 by default, so 720 frames. The screw turns about z, the camera keys
are placed with `beatTime` on beats 0, 12, 24, 32, 40 and 48, and the four
lights fade up over time. It reads `examples/screw/` relative to the current
directory, and the README says to run it from the repository root.

## 5. Findings

Each finding says whether it was observed by running something or comes from
reading the code.

### 5.1 The example loads the mesh and score before reading its arguments

`examples/screw/Main.hs` lines 63 to 69:

```haskell
main = do
  screw <- loadCoscad ".vidmaker-cache" "examples/screw/screw.coscad" >>= either die pure
  music <- loadMusic "examples/screw/screw-rise.neomusic" >>= either die pure
  videoMain Video
```

Argument handling happens inside `videoMain`, after both loads. So a
mistyped command, or no command at all, fails if the score cannot be loaded,
and never reaches the usage message.

**Ran**, on `39c81dd` and again on `279cec8`, with the FashionBass samples
not present on the box. `vidmaker-screw` with no arguments, with
`frame 1 x.png --size 101x100`, with `frame 0`, and with `frame 721` each
exited 1 with:

```
recording not found: bass/fashionbass.sfz (searched next to the document and in the sample directories: NEOMUSIC_SAMPLES, or else the directory 'neomusic samples path' prints). The example libraries (VSCO 2 CE, rooms, Salamander, Meta guitars, drums, bass) are fetched and checksummed by: neomusic samples fetch
```

The first of these runs also wrote `.vidmaker-cache/`, so the mesh was
compiled or loaded before the score failed.

The README's Limits section says frames need the score's samples. It does not
say that asking for the usage does too. Parsing the arguments first, or
loading the score only for commands that need it, would separate the two.
Whether `frame` and `frames` should need the samples at all is a separate
question: they need `beatTime`, which comes from the loaded score.

### 5.2 A truncated mesh cache can load silently

`readTriangles` in `src/Vidmaker/Mesh.hs` (lines 91 to 99) checks only that
the file length is a multiple of 72:

```haskell
when (B.length bytes /= count * 72) (ioError (userError (path ++ ": damaged mesh cache; delete it")))
```

A file that lost whole triangles still passes.

**Ran**, on a copy of the example's cache in a scratch directory:

- The intact copy returned `Right: triangles 32626`.
- With the last 7,200 bytes (100 triangles) removed, leaving 2,341,872 bytes,
  a multiple of 72, it returned `Right: triangles 32526` and exited 0.
- With 10 bytes removed, it exited 1 with
  `cache: user error (.../screw-7dce3cbeb5fea706.tris: damaged mesh cache; delete it)`.

The damaged-cache error is thrown as an exception rather than returned as a
`Left`, unlike the other `loadCoscad` errors. The write path renames a
finished temporary file into place, so an interrupted write by vidmaker
itself should not leave a truncated cache; a truncated file could still come
from a full disk, a copy, or another tool. A stored triangle count or
checksum would catch it.

### 5.3 The cache key is only the source text

**Read.** The cache name uses the base name of the path and a hash of the
source bytes (`Mesh.hs` lines 76 and 88). It does not include the CoScad
revision or vidmaker's own normal smoothing, which is recomputed on load from
the cached triangles but depends on `fromTriangles`. If the pinned CoScad
changes its tessellation, or the cache format changes, an existing `.tris`
file with the same source would still be used. The README warns only that the
cache stores the machine's byte order.

The cache is also written through a fixed temporary name, `cached ++ ".tmp"`
(lines 84 and 85). Two processes compiling the same uncached part into the
same cache directory at the same time would write the same temporary file.
This was not tried.

### 5.4 Looking straight up or down loses the orientation

**Read, then ran.** In `lookAt` (`Scene.hs` line 79), the camera's right
vector is `normalize (cross fwd (V3 0 0 1))`, which is zero when the camera
looks straight up or down. In `areaLight` (line 63), the upright axis is
`normalize (V3 0 0 1 ^-^ (dot (V3 0 0 1) facing *^ facing))`, which is zero
when the light points straight up or down. `normalize` returns a zero vector
unchanged (`Vec.hs` line 29).

A probe called both straight down:

```
lookAt straight down right: V3 0.0 (-0.0) 0.0 up: V3 0.0 0.0 0.0
areaLight straight down x: V3 0.0 (-0.0) 0.0 y: V3 0.0 0.0 0.0
```

The screw example does not point its camera or lights straight up or down.
A fallback axis for these cases, or an error, would make the behaviour
defined.

### 5.5 Triangles crossing the near plane are dropped whole

**Read.** `rasterize` (`Render.hs` line 135) draws a triangle only when
`az > 0.1 && bz > 0.1 && cz > 0.1`. There is no clipping against the near
plane, so a triangle with one corner at or behind the near plane is left out
entirely. A camera that moves close to or into the geometry would lose
faces. This was not rendered.

### 5.6 No tests, no CI and no licence

**Read.** `vidmaker.cabal` has no test suite, the repository has no
`.github/` directory, and GitHub reports 0 workflow runs. There is no
LICENSE file. Nothing checks the build, the curves, the cache or the
command line automatically.

### 5.7 Smaller issues

- **`frame` needs the output directory to exist.** **Ran**, with a
  music-free probe program: `frame 1 nodir/still.png` failed with
  `cli: nodir/still.png: withBinaryFile: does not exist (No such file or directory)`.
- **Threading is set only on the example.** **Read.** Only
  `vidmaker-screw` has `-threaded -rtsopts "-with-rtsopts=-N"`
  (`vidmaker.cabal` line 50). `renderFrames` starts one worker per
  capability, so a new video program that leaves these options out renders
  one frame at a time. The README could say that a new program needs them.
- **"Statically linked".** **Read, and checked with `ldd`.** The comment in
  `cabal.project` says "one statically linked program". On this Linux
  x86-64 box the built `vidmaker-screw` links `libstdc++`, `libgmp` and
  `libz` dynamically. The Haskell code of CoScad and NeoMusic is linked in,
  which is probably what the comment means.
- **Frame names use four digits.** **Read.** `framePath` uses
  `frame_%04d.png` (`Video.hs` line 40). This is fine for 720 frames; a
  video with more than 9,999 frames was not tried.
- **Resuming keeps old frames.** **Read.** `renderFrames` keeps frames that
  already exist, whatever size or scene they were rendered with. The README
  already says to delete the frames directory after changing the scene or
  the size.

### 5.8 Curve edge cases

**Ran**, for completeness. Duplicate key times and `smoothstep` with equal
ends did not produce NaN in the cases tried:

```
spline duplicate times at key: 1.0
spline duplicate times after: 5.75
linear duplicate times: 1.0
smoothstep a==b before: 0.0 after: 1.0
spline unsorted: 1.03125
```

`spline`'s documentation says the keys are sorted by time. The unsorted
result above shows it does not sort them; it assumes they are sorted.

## 6. The voiceover scripts

`c6d1081` added `examples/screw/narrate.py` and
`examples/screw/voiceover.sh`; `279cec8` changed `voiceover.sh` to make the
close-microphone voice the default.

### 6.1 How they fit the architecture

They are outside the Haskell library. Nothing under `src/` changed, and
neither `vidmaker.cabal` nor the README mentions them.

- `narrate.py` is a `uv` script (Python 3.10 to 3.12 by its
  `requires-python`, with `kokoro-onnx`, `soundfile` and `numpy`). It
  speaks one of two scripts, `picture` (the default) or `sections`, with
  Kokoro, and writes one WAV per line (`line1.wav` and so on). It prints one
  tab-separated line per phrase: path, start in seconds, length, text. The
  model files are read from `~/.cache/kokoro` or `$KOKORO_DIR`.
- `voiceover.sh` runs `narrate.py`, delays each line to its start with
  FFmpeg `adelay`, mixes the lines, EQs and compresses the voice, lowers and
  ducks `out/frames/music.wav` under the voice, limits and fades the mix,
  and muxes it with the video stream copied from the input. The defaults are
  `out/screw.mp4` in and `out/screw-voiceover.mp4` out.

So the narration is a post-processing step on the finished MP4 and the
`music.wav` that `encode` leaves in the frames directory. The phrase times
are fixed seconds in `narrate.py`, not `beatTime` values, so they are not
tied to the score's clock the way the camera keys are.

### 6.2 Observations

- **The README says Python is not involved.** **Read.** `README.md` line 15
  still says "No Blender, OpenSCAD or Python is involved." The README was not
  changed by these commits, and it does not mention the voiceover, `uv`,
  Kokoro or the model files.
- **The default input path differs from the README's example command.**
  **Read.** `voiceover.sh` line 25 defaults to `out/screw.mp4`, while the
  README's render command writes `screw.mp4` (line 30). Following the README
  and then running `voiceover.sh` with no arguments would look for a
  different file, unless the video was rendered to `out/screw.mp4`.
- **`out/` must already exist.** **Ran.** With no `out/` directory,
  `sh examples/screw/voiceover.sh` exited 2 with
  `examples/screw/voiceover.sh: 34: cannot create out/voice-picture.tsv: Directory nonexistent`.
  A normal `render` creates `out/frames`, and so `out/`, but a render with
  `--frames` pointing elsewhere would not.
- **The narration runs before the inputs are checked.** **Ran.** With
  `out/` present but no video and no `out/frames/music.wav`, the script ran
  `uv`, which installed the Python packages, and then failed in Kokoro:
  `onnxruntime.capi.onnxruntime_pybind11_state.NoSuchFile: [ONNXRuntimeError] : 3 : NO_SUCHFILE : Load model from /home/box/.cache/kokoro/kokoro-v1.0.onnx failed:Load model /home/box/.cache/kokoro/kokoro-v1.0.onnx failed. File doesn't exist`.
  It exited 1 and left an empty `out/voice-picture.tsv`. Checking that the
  input video and `music.wav` exist first would give a clearer message.
- **Hard-coded length.** **Read.** Line 55 fades out at `st=29.4` and line
  56 passes `-t 30`, both fixed to the 30 second example. `encode` computes
  its fade from `videoSeconds`.
- **Fixed music path.** **Read.** Line 45 always reads
  `out/frames/music.wav`, so a render that used `--frames DIR` with another
  directory would not be found.
- **Style check.** **Ran.** `VOICE_STYLE=bogus sh examples/screw/voiceover.sh`
  printed `VOICE_STYLE must be hall or close` and exited 1.
- **Syntax.** **Ran.** `sh -n examples/screw/voiceover.sh` and
  `python3 -m py_compile examples/screw/narrate.py` both succeeded.

The scripts are specific to the screw example, which is reasonable for a
first version. If narration becomes general, the phrase timing could use
`beatTime`, and the paths and length could come from the render.

## 7. What was run

On `39c81dd`:

- `cabal build all -w ghc-9.8.4 -j2` succeeded with no warnings. The box
  first lacked `g++` and `libgmp`; the first attempt failed with
  `/usr/bin/ld: cannot find -lgmp`. Both were installed on the box, and the
  build then succeeded.
- The example program was run as described in §5.1.
- A still of the cached screw mesh (32,626 triangles) was rendered at
  768x432 through the library, without the score, with a fixed camera and
  two lights rather than the example's scene. It shows the screw, the
  knurled head and the floor. A second still took 7,618 ms on one run on
  this box, which is not comparable with the README's "about 6 s" on a Mac
  mini M4.
- A music-free probe program used `videoMain` to check the usage errors,
  rendered 24 frames of an empty scene, and encoded them. ffprobe reported
  h264, 160x90, 1.000000 s and 24 frames.
- The curve, camera, light and cache probes in §5.

On `279cec8`:

- `git diff 39c81dd origin/main` shows only the two added scripts.
- The example with no arguments, the curve, camera and light probe, the
  cache truncation probe and the missing output directory case were rerun,
  with the same results.
- The voiceover script was run as described in §6.2.

## 8. What was not checked

- The example's own command line past loading the score, because the
  FashionBass samples were not on the box.
- The soundtrack, encoding with music, and the full 720 frame render.
- The picture produced by the example's own camera and lighting.
- The voiceover output: no narration was generated, because the Kokoro model
  files were not on the box.
- macOS, Linux arm64 and GHC versions other than 9.8.4.
- Two processes writing the same mesh cache at once (§5.3), and a camera
  crossing the near plane (§5.5).
