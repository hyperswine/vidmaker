# A vidmaker language: initial intent

Kind: **initial intent**, 27 December 2026. This page is a proposal for
discussion. It is not a decided design, and none of the syntax below is
implemented. Vidmaker at `80f2b45` still describes every video as a Haskell
program. The [README](../README.md) lists that under Limits: "Scenes are
Haskell values. There is no `.vid` text format yet."

The question this page answers is whether vidmaker could have a language in
the same family as [NeoMusic](https://github.com/hyperswine/neomusic) and
[CoScad](https://github.com/hyperswine/coscad): similar surface syntax,
functional semantics, parsed and interpreted by vidmaker's Haskell
implementation.

Every `.vid` fragment on this page is **proposed syntax**. Existing
`.coscad`, `.neomusic` and Haskell examples are cited from the tree.

## 1. What the language is for

A `.vid` file would describe one video: the same `Video` value that
`src/Vidmaker/Video.hs` already renders. Geometry stays in `.coscad`. Music
stays in `.neomusic`. The language places meshes, materials, lights, the
camera and curves in time, then samples that description once per frame, the
same way `videoScene t` does today.

The aim is a film that can be read, checked and rendered without writing a
new Haskell `main`. The two current films are the measure:

- the screw cinematic, `examples/screw/Main.hs`: one mesh, a turn about z,
  camera keys on the score's beats, lights fading up;
- the screw-lift explainer, `examples/lift/Main.hs`: several meshes cut from
  one `.coscad` model, motion from the machine's ratios, camera keys in
  seconds.

Haskell programs remain for scenes the first language cannot say. The lift's
belt tick marks (`beltMarks` in `examples/lift/Main.hs`) are one such scene:
they are triangles built in Haskell, not a CoScad mesh.

A generic interpreter, if Jack wants one, would sit beside the library. The
Haskell API stays the semantics.

## 2. What vidmaker is today

A video is a Haskell value. `Video` holds fps, length in seconds, default
size, `videoScene :: Double -> Scene`, and optional `Music`. Frame `n` (from
1) shows the scene at `(n - 1) / fps`. `videoMain` is the command line:
`render`, `frames`, `frame`.

| Module | Role |
|---|---|
| `Vidmaker.Vec` | `V3`; millimetres, z up |
| `Vidmaker.Curve` | `spline`, `linear`, `eased`, `smoothstep`, `ramp` over seconds |
| `Vidmaker.Mesh` | `loadCoscad`, `loadCoscadPart`, mesh `transform` |
| `Vidmaker.Scene` | materials, `object`, `spunAbout`, `areaLight`, `Floor`, `lookAt`, `Scene` |
| `Vidmaker.Music` | `loadMusic`, `beatTime`, `writeMusic`, `musicSeconds` |
| `Vidmaker.Render` / `Vidmaker.Metal` | scene to image |
| `Vidmaker.Video` | frames, encode, `videoMain` |

`Scene` (`src/Vidmaker/Scene.hs`) is objects, an optional floor on z = 0,
lights, `sceneWorld` and `sceneBackdrop` as `V3 -> V3`, a camera, exposure
and occlusion. An `Object` is a mesh, a material, and frame maps so bump and
highlights move with the part. The only object-motion helper is `spunAbout`:
rotate about z, then translate. `Mesh.transform` can move a mesh with any
point and normal functions.

`loadCoscad` parses a `.coscad` file with CoScad's `parseProgramNamed` and
meshes `main` with `nativeCSGMesh`. `loadCoscadPart` rewrites the file's
`main =` line so one model can yield several moving meshes
(`src/Vidmaker/Mesh.hs`). `loadMusic` uses NeoMusic's `loadDocument`.
`beatTime` converts a written beat to seconds through the score's tempo map
(`src/Vidmaker/Music.hs`).

There is no scene language. Narration is a separate text format,
`START_SECONDS | phrase` (`examples/screw/narration.txt`), mixed later by
`tools/voiceover.sh`.

## 3. The shared spine from NeoMusic and CoScad

The two languages are siblings in spirit. They do not share a parser: CoScad
uses Megaparsec (`coscad.cabal`), NeoMusic uses Parsec (`neomusic.cabal`).
Vidmaker depends on neither parser today (`vidmaker.cabal`).

What they share, and what a vidmaker language should copy:

- one definition per line: `name = expression`;
- application by juxtaposition: `box 40 30 4`, `answer [x]`;
- first-order functions, fixed arity, no recursion;
- numbers kept apart from the domain value (a shape, or music);
- reserved keywords;
- conveniences as definitions where possible (NeoMusic's prelude; CoScad's
  `shape` definitions);
- a Haskell library that parses text and interprets it into the semantic
  type the rest of the program already uses (`Shape`, `Score`).

What they do not share, and where a vidmaker language has to choose:

| | CoScad | NeoMusic |
|---|---|---|
| Entry | `main` is the shape that is rendered | part lines `name: music` |
| Order | definitions resolve by dependency | bindings may refer forward; parts are evaluated after headers |
| Composition | `|>` pipelines, booleans | juxtaposition sequences, `&` overlays |
| Spelling | glyphs, lowercase words, and `!simple` capitals | words only |
| Time | none in a part file | exact rationals in written beats |
| Comments | `//` | `--` |
| Continuation | a line starting with `|>` | a line starting with whitespace |

CoScad word form, from the README quickstart:

```
plate = box 40 30 4
post  = zcyl 5 20
main  = plate |> at top post |> cutat top 0 0 -10 (zcyl 2 60)
```

CoScad glyph form, from `vscode/examples/simple_transform.coscad`:

```
cube1 = ■ 10
moved_cube = χ 5 cube1
main = moved_cube
```

CoScad `!simple` form, from `examples-next/a.coscad`:

```
!simple
main = Box 16 16 10
```

Vidmaker's own parts already use the lowercase word and pipeline style
(`examples/screw/screw.coscad`, `examples/lift/lift.coscad`). Both CoScad
spellings are kept in 2.0 (`docs/REFERENCE.md` in that repository).

NeoMusic, from `examples/neomusic/twinkle.neomusic`:

```
tempo 100
tuning 12 at C4
instrument right = piano  staff treble
a     = 0 0 7 7 9 9 7:2
right: a b c c a b
```

Vidmaker's scores use the same language (`examples/screw/screw-rise.neomusic`,
`examples/lift/lift.neomusic`). NeoMusic has no glyph spelling. Its compact
notation is numbers, `:`, `&` and juxtaposition. Signals are values over a
note's sounding time. The prelude (`src/NeoMusic/prelude.neomusic`) is
ordinary definitions.

A vidmaker language should copy the shared spine, CoScad's `main` plus
pipelines (a video is a constructed scene), and NeoMusic's time (curves as
values, a score as the clock). Glyphs and `!simple` capitals belong to
CoScad's history.

CoScad evaluates a part while parsing, producing `Shape`
(`Coscad.Parser.Program`). NeoMusic keeps an expression AST and evaluates it
to `Score` (`NeoMusic.Language.evaluate`). Either shape works for `.vid`.
An AST is easier to type-check and to interpret once per frame.

## 4. Proposed surface and semantics

This section is proposed. Open choices are marked **open**.

### File

- Extension `.vid`, the name the README already uses. **Open:** `.vid` or
  `.vidmaker`.
- Definitions `name = expression`. `main` is the video.
- Comments: **open**, `//` or `--` (section 6).
- Continuation: **open**, a line starting with `|>` (CoScad) or a line
  starting with whitespace (NeoMusic). The examples below use `|>`.
- Juxtaposition application, `$` for the rest of the line, `[ ... ]`
  grouping.
- Word spelling only.
- First-order functions. `#` marks a number parameter, as in NeoMusic. No
  recursion.
- Headers, once each: `fps`, `size`, `seconds`, `music`.

Numbers in the language are `Double`, matching `Vidmaker.Curve` and scene
lengths. Beats that feed `beatTime` stay `Rational`, matching
`Vidmaker.Music`. Lengths are millimetres, z up. Angles in the proposed
examples are degrees, CoScad's convention; the Haskell examples already write
`deg (...)`.

### Values

| Type | Meaning | Maps to |
|---|---|---|
| Number | scalar | `Double` |
| Vec | `x y z` | `V3` |
| Curve | number over seconds | `Double -> Double` |
| Mesh | compiled part | `Mesh` |
| Material | surface | `Material` |
| Object | placed mesh | `Object` |
| Light, Floor, Camera | as now | the same records |
| World | radiance from a direction | a closed form that becomes `V3 -> V3` |
| Scene | one instant, or a shot sampled over time | `Scene` |
| Video | the film | `Video` |

A curve is the time analogue of a NeoMusic signal: a value that can be
sampled. Objects, lights and cameras may take curves wherever the Haskell
examples already compute a number from `t`.

### Combinators

**Time.** `spline`, `eased`, `linear`, `ramp`, `smoothstep`, the same
meanings as `Vidmaker.Curve`. Keys are `(time, value)`. `beat n` is
`beatTime music n` and needs a `music` header.

**Objects.** `object material mesh` places a mesh. Proposed pipelines:
`move dx dy dz`, `spinz deg`, `spinz deg about x y z` (today's `spunAbout`).
`rotx` and `roty` wait on matching `Object` maps in `Vidmaker.Scene`.
`with objects` collects the scene list. Vidmaker has no 2D compositor;
"layer" here means an object in that list.

**Scene.** `scene |> with … |> floor … |> lights … |> camera … |> world … |>
backdrop … |> exposure … |> occlusion …`. A scene whose fields are curves is
a shot, sampled at each frame time.

**Cuts.** `cut shot` holds one shot for the whole film, which is what both
current examples do: one `Scene` function, camera keys doing the cutting.
`then` for sequencing shots is a feature with pros and cons in section 6,
not a decided combinator.

**Audio.** `music "file.neomusic"` loads through `loadMusic`. The score is
the soundtrack and, when `beat` is used, the clock. `seconds` stays
independent of `musicSeconds`: the lift is 56 s of picture over a 54 s score
(`examples/lift/Main.hs`, `examples/lift/lift.neomusic`).

**Parts.** `coscad "file.coscad"` is `main`. Taking one piece of a larger
model is section 6 (named extraction versus today's expression rewrite).

### Mapping onto `Video`

1. Parse headers and definitions.
2. Load every `coscad` and `music` path (IO, the mesh cache,
   `NEOMUSIC_SAMPLES`).
3. Evaluate `main` to fps, seconds, size, music, and a scene as a function
   of time.
4. For each frame, sample curves at `t`, build `Scene`, call the existing
   renderer.

Sampling is the interpreter. Curves become the same `spline` / `eased`
closures the examples already use. `sceneWorld` and `sceneBackdrop` become
Haskell functions built from a closed set of forms, because Metal already
tabulates those functions each frame (`src/Vidmaker/Metal.hs`).

`object` plus `spinz` plus `move` can be implemented with `Mesh.transform`
and the same `objLocal` / `objWorldDir` updates `spunAbout` already does.
The language should not invent object frames the renderer cannot shade.

### Reuse, and what to write fresh

Reuse:

- `loadCoscad`, `loadCoscadPart`, the mesh cache;
- `loadMusic`, `beatTime`, `writeMusic`;
- `Vidmaker.Scene`, `Curve`, `Vec`, `Video`, both renderers, and
  `videoMain`'s frame and encode path;
- CoScad and NeoMusic as libraries. A `.vid` file names their files. It
  does not embed their grammars.

Write fresh:

- `Vidmaker.Language`: lexer, AST, evaluator;
- a small prelude of ordinary `.vid` definitions, in NeoMusic's style;
- optionally a `vidmaker` executable that interprets a `.vid` file.

Do not reuse `Coscad.Parser` or `NeoMusic.Language` as the `.vid` parser.
Their grammars are shapes and scores. Megaparsec is CoScad's parser library;
Parsec is NeoMusic's. **Open:** which one vidmaker adds.

## 5. Preliminary examples

All of the `.vid` below is **proposed syntax**. Paths name files that exist
in this repository.

### 5.1 Short screw study

An 8-second study: the screw mesh, turning, camera keyed on the existing
score, one light fading up. It uses the same parts, score, materials, beat
clock and camera idea as `examples/screw/Main.hs`, in the proposed language.
It is not a reprint of the 30-second cinematic.

```
// PROPOSED. Not an existing file.
fps 24
size 768 432
seconds 8
music "examples/screw/screw-rise.neomusic"

hover = 2.5
screw = coscad "examples/screw/screw.coscad"
steel = metal 0.70 0.69 0.67 0.2
  |> anisotropy 0.35
  |> bump 0.03

turn = spline [(0, 0), (8, 40)]
hero = object steel screw
  |> spinz turn
  |> move 0 0 hover

orbit  = spline [(beat 0, -25), (beat 12, 10)]
radius = spline [(beat 0, 9), (beat 12, 8.5)]
height = spline [(beat 0, hover + 0.6), (beat 12, hover + 6)]
focus  = spline [(beat 0, hover + 1.6), (beat 12, hover + 5.5)]

eye = vec (0, negate radius, height) |> spinz orbit
cam = lookat eye (vec (0, 0, focus)) 50

fade = ramp (0, 0) (1.7, 1)
key = arealight (vec (26, 34, 18)) (vec (0, 0, hover + 5.5)) (4, 60) (0.16 * fade) (vec (0.75, 0.86, 1.0))

studio = gradient
  (0.40, vec (0, 0, 0))
  (0.55, vec (0.012, 0.014, 0.018))
  (1.00, vec (0.100, 0.110, 0.130))

main = scene
  |> with [hero]
  |> floor (gloss 0.17) 0.004
  |> lights [key]
  |> camera cam
  |> world studio
  |> backdrop (const (vec (0, 0, 0)))
  |> exposure 1
  |> occlusion 0
```

- Headers fix `Video`'s fps, size and length, and load the score.
- `coscad "..."` compiles `screw.coscad`'s `main` through the existing mesh
  cache.
- `metal` / `anisotropy` / `bump` build the same `Material` as the screw
  example.
- `turn`, `orbit`, `radius`, `height` and `focus` are curves. `beat 0` and
  `beat 12` are seconds from `beatTime`.
- `object` then `spinz turn` then `move` is the screw turning above the
  floor.
- `vec (...)` builds a `V3` whose components may be curves. `spinz orbit`
  turns that eye point about z, matching
  `rotZ (deg (key orbit)) (...)` in `examples/screw/Main.hs`.
- `lookat` is `lookAt`. `arealight` is `areaLight`; watts follow the curve
  `fade`.
- `studio` is a closed world: a piecewise gradient in the direction's z,
  the same idea as `studio` in the screw scene.
- `main = scene |> …` builds a `Scene` sampled at `t`, then a `Video`.

### 5.2 Beat-keyed camera

The screw example places camera keys on beats 0, 12, 24, 32, 40 and 48
(`examples/screw/Main.hs`). Proposed:

```
// PROPOSED.
music "examples/screw/screw-rise.neomusic"

orbit = spline [
  (beat 0,  -25),
  (beat 12,  10),
  (beat 24,  70),
  (beat 32, 130),
  (beat 40, 200),
  (beat 48, 215) ]
```

`beat n` is an ordinary number expression. The curve's time axis is still
seconds: `beatTime` converts each key before `spline` sees it. A film with
no `music` header cannot use `beat`.

### 5.3 Named part from a larger `.coscad` model

`examples/lift/lift.coscad` defines `drive`, `screw`, `idler`, `belt` and
`platform`, and ends `main = asm`. Today's lift program takes those pieces
with `loadCoscadPart` and a replacement `main` expression
(`examples/lift/Main.hs`). Two proposed spellings; which one to adopt is
**open** (section 6):

```
// PROPOSED. Named definition, if the loader reads CoScad's table.
drive = coscad "examples/lift/lift.coscad" drive

// PROPOSED. Today's rewrite, spelled in the language.
drive = coscad "examples/lift/lift.coscad" "drive"
base  = coscad "examples/lift/lift.coscad"
  "base |> add (carriage |> rotz 180 |> move ix i_y 0) |> add (...)"
```

The second form can already express the lift's `base` mesh, whose
replacement `main` is a long CoScad expression, not a single name.

### 5.4 Function definition

```
// PROPOSED.
hover = 2.5
stainless = metal 0.70 0.69 0.67 0.2
  |> anisotropy 0.35
  |> bump 0.03

turned #mesh #angle = object stainless mesh
  |> spinz angle
  |> move 0 0 hover

hero = turned screw (spline [(0, 0), (30, 150)])
```

`#mesh` and `#angle` follow NeoMusic's `#` number parameters, extended here
to any non-number value. Fixed arity, juxtaposition at the call, no
recursion. A curve is a legal argument: `turned` does not sample it; the
interpreter samples `spinz` each frame.

A light helper in the same style:

```
// PROPOSED.
keylight #from #to #watts = arealight
  (vec (26, 34, 18))
  (vec (0, 0, hover + 5.5))
  (4, 60)
  (#watts * ramp (#from, 0) (#to, 1))
  (vec (0.75, 0.86, 1.0))
```

Whether `#` is required on every non-music-style parameter, or only on
numbers, is **open**. NeoMusic uses `#` only for numbers because a bare
name in music position is music. Vidmaker has more value kinds, so the
rule needs a decision.

### 5.5 Multi-shot sequence

Both current films are one continuous scene. If Jack wants edited shots,
a proposed form is:

```
// PROPOSED. Sequencing is not decided.
wide = scene |> with [machine] |> camera (lookat (vec (250, -180, 165)) (vec (55, 60, 40)) 35)
close = scene |> with [machine] |> camera (lookat (vec (-70, 215, 52)) (vec (19, 100, 36)) 50)

main = video
  |> seconds 16
  |> then (cut wide  |> seconds 8)
  |> then (cut close |> seconds 8)
```

`then` concatenates in time. Each shot is a `Scene` sampled on its own
local clock, or on the film clock: **open**. The lift's camera already
moves between shots with `eased` keys in one `Scene`
(`examples/lift/Main.hs`); that film does not need `then`.

### 5.6 Lift motion, if numeric functions are in the language

The lift's platform height is `9 - 9 * cos (2 * pi * t / 8)`
(`liftAt` in `examples/lift/Main.hs`). Proposed, and only if `sin` / `cos`
are accepted (section 6):

```
// PROPOSED.
lead = 12
lift = 9 - 9 * cos (2 * pi * t / 8)
screw_turns = lift / lead
screw_angle = screw_turns * 360 + 60
drive_angle = screw_turns * 360 / 3
```

Here `t` is time in seconds, sampled each frame. Whether `t` is a reserved
name is **open**. Without `sin` / `cos`, this film stays a Haskell program.

## 6. Features that could be useful

Each item is a candidate. Pros and cons are listed so Jack can choose.
Nothing in this section is decided.

### Headers: `fps`, `size`, `seconds`, `music`

`fps 24`, `size 768 432`, `seconds 30`, `music "score.neomusic"`.

Pros:

- The same four facts `Video` already needs, written once, like NeoMusic's
  `tempo` and `master`.
- A checker can read length and size without building a scene.
- `music` makes `beat` legal and gives `render` a soundtrack.

Cons:

- Defaults have to be chosen (the examples use 24 fps and 768x432).
- `size` in the file can disagree with `--size` on the command line
  (`videoMain` already lets `--size` override `videoSize`).
- `seconds` independent of the score is right for the lift and surprising
  if a reader expects the picture to follow the music.

**Open:** default fps and size; whether `seconds` may be omitted when a
score is present.

### Curves as values

`spline`, `eased`, `linear`, `ramp`, `smoothstep` produce a curve. A curve
may stand wherever a number is sampled over time: a camera coordinate, a
spin angle, a light's watts.

Pros:

- Matches `Vidmaker.Curve` and both current films.
- A camera path is a few named curves, as in `examples/screw/Main.hs`.
- Sampling stays in the interpreter; the language does not need a lambda.

Cons:

- Mixing a curve and a number needs a rule (`hover + 0.6` when `hover` is
  a number is easy; a curve plus a curve needs lifting).
- `spline` today assumes keys are sorted by time (`src/Vidmaker/Curve.hs`).
  The language should sort or reject unsorted keys.
- Nested curves (a curve of curves) are unnecessary and should be an error.

**Open:** whether a bare number is a constant curve, or a separate type
that lifts only in curve positions.

### Beat as the clock, versus seconds as the default

Two clocks already exist. The screw keys the camera with `beatTime`. The
lift keys the camera in seconds and can render frames without the score.

Pros of seconds as the default:

- `videoScene` is already a function of seconds.
- The lift's `frame` and `frames` need no samples
  (`examples/lift/Main.hs`).
- A film with no music still has a clock.

Cons of seconds as the default:

- Beat-keyed films write `beat n` at every key, which is noisier than
  writing beat numbers.

Pros of beats as the default when `music` is present:

- Matches the screw cinematic: cuts sit on the score.
- Keys stay readable as beat numbers.

Cons of beats as the default:

- Tempo changes make a beat key a different number of seconds; authors
  already have to think about that with `beatTime`.
- The lift would still need seconds, so the language needs both clocks
  anyway.
- Loading a score for `beat` currently needs `NEOMUSIC_SAMPLES`
  (`README.md`, Limits).

**Open:** seconds as the default, with `beat n` when a score is loaded; or
beats as the default whenever `music` is present.

### `//` versus `--` comments

Pros of `//`:

- Matches CoScad and the `.coscad` files vidmaker already ships.
- `--` is a prefix of nothing in CoScad; `//` is familiar next to those
  files.

Cons of `//`:

- Vidmaker's Haskell and NeoMusic both use `--`. A `.vid` file next to
  `Main.hs` would use a different comment.

Pros of `--`:

- Matches NeoMusic, Haskell, and `examples/screw/screw-rise.neomusic`.

Cons of `--`:

- Disagrees with the `.coscad` files a `.vid` film will sit beside.
- NeoMusic's `--` interacts with quoted strings
  (`NeoMusic.Language.stripComment`); a vidmaker lexer would need the same
  care if paths are quoted.

**Open:** `//` or `--`. The examples on this page use `//`.

### `|>` pipelines

`hero = object steel screw |> spinz turn |> move 0 0 hover`.

Pros:

- The same reading as CoScad: left to right, loosest binding.
- Object placement is a chain of transforms, which is how `spunAbout`
  already works.
- Continuation by a leading `|>` is already how the screw part is written.

Cons:

- NeoMusic does not use `|>`; a reader coming from scores learns a second
  combinator.
- Pipeline stages need a fixed vocabulary (`spinz`, `move`, `with`,
  `camera`). Adding a stage is a language change unless stages are just
  functions.
- `$` and parentheses are still needed for nested arguments, as in CoScad.

**Open:** pipelines as the main composition form, or NeoMusic-style
juxtaposition and `&` for overlaying objects.

### First-order functions and `#` number parameters

`turned #mesh #angle = …`, called as `turned screw 40`.

Pros:

- Same family as NeoMusic (`hold #k x = …`) and CoScad
  (`rib = shape (span, h) …`).
- Camera rigs, light fades and repeated screws can be named once.
- Fixed arity keeps calls readable without parentheses everywhere.
- No recursion keeps evaluation finite, which matters when every frame
  samples the scene.

Cons:

- Vidmaker has more value kinds than NeoMusic's music-or-number split, so
  parameter kinds need a rule.
- CoScad's shape parameters are numbers only; a mesh parameter is new.
- Authors who want a loop over three screws will ask for `repeat`, which
  CoScad has and this proposal does not yet include.

**Open:** `#` on numbers only, or on every parameter; whether a later
`repeat` belongs in the first language.

### A prelude

A small file of ordinary `.vid` definitions, read before every film, in
NeoMusic's style (`src/NeoMusic/prelude.neomusic`). Candidates: `stainless`
as a material helper, `studio` as a world, `deg` if angles are stored in
radians internally.

Pros:

- Conveniences stay readable and overridable, NeoMusic's reason for a
  prelude.
- The grammar stays small.

Cons:

- A prelude that encodes one film's studio look becomes a hidden default.
- Shadowing rules have to match NeoMusic: a film's own name replaces the
  prelude's, and prelude bodies keep the prelude's names.
- Vidmaker has no prelude today; the first films may not need one.

**Open:** ship a prelude in the first version, or wait until two films
share a definition.

### Named part extraction

Take `drive` from `lift.coscad` by name, rather than by rewriting `main`.

Pros:

- Matches how the lift thinks about the model: one mesh per moving part.
- `parseProgramNamed` already returns the definition table
  (`Coscad.Parser`).
- Avoids `loadCoscadPart`'s source-text rewrite (`src/Vidmaker/Mesh.hs`),
  which depends on a line starting with `main =` or `main=`.

Cons:

- Some lift meshes are not a single definition. `base` is a long
  expression (`examples/lift/Main.hs`). Named extraction alone cannot
  replace today's API.
- A definition that is a number, not a shape, must be an error.
- CoScad is pinned by commit; reading the table is another use of modules
  the README says are not a promised API.

**Open:** names only; expressions only (today's rewrite); or both.

### Object transforms beyond spin about z

Today `spunAbout` is the only object motion helper. The lift raises the
platform with `spunAbout 0 offset`. `Mesh.transform` can already apply any
point function.

Pros of adding `move`, `rotx`, `roty`, `rotz` as object pipelines:

- The language can place a part that was modelled in another orientation.
- The lift's screw meshes are spun about z after being compiled in the
  part's own axes; other films will not be so convenient.

Cons:

- `Object` carries `objLocal`, `objWorldDir` and `objTangent`. A new
  transform must update those maps or bump and highlights stay in the
  wrong frame (`src/Vidmaker/Scene.hs`).
- `object` currently assumes highlights run around the mesh's z axis.
  A part rotated onto its side needs a tangent rule.
- Each new transform is renderer work, not only language work.

**Open:** first language limited to `move` and `spinz` (enough for both
current films), or a full rigid transform in `Vidmaker.Scene` first.

### Closed world and backdrop forms

`const`, `gradient`, scaled by a curve. No arbitrary `V3 -> V3`.

Pros:

- Both examples' worlds are simple: a studio gradient, a sky that depends
  on z (`examples/screw/Main.hs`, `examples/lift/Main.hs`).
- Metal tabulates world and backdrop over 128 x 256 directions each frame
  (`src/Vidmaker/Metal.hs`). A closed form is easy to tabulate.
- A checker can reject a world that is not a function of direction.

Cons:

- A film that wants a more elaborate sky needs a new form or a Haskell
  escape.
- The screw world also fades up with `ramp (2.5, 0) (5.5, 1) t`. The
  language needs "world scaled by a curve" or that fade stays in Haskell.
- Fine detail in a backdrop is already softened by the GPU tabulation.

**Open:** the first set of forms; whether a world may be scaled by a curve.

### `then` for sequencing shots

Pros:

- A film can be written as wide, then close, then wide again, without
  packing every camera key into one spline.
- Shot length can be checked against `seconds`.

Cons:

- Both current films are one continuous scene; `then` is unused by them.
- Local time versus film time, and what happens to object motion across a
  cut, need rules.
- `videoScene` is one function of film time. Sequencing is a new layer
  above `Scene`.
- The lift already moves between shots with `eased` keys.

**Open:** include `then` in the first language, or keep one shot and
camera keys.

### Dissolves

A dissolve would blend two shots over a fraction of a second.

Pros:

- Edited films often want a blend rather than a cut.

Cons:

- The renderer draws one `Scene` per frame. A dissolve is two scenes and a
  blend, which neither `Vidmaker.Render` nor `Vidmaker.Metal` does today.
- Camera, lights and exposure would all need blend rules.
- A cut is enough for both current films.

**Open:** leave dissolves out until the renderer can draw one. This page
does not propose dissolve syntax.

### Numeric functions such as `sin` and `cos`

CoScad already has `sin`, `cos`, `pi` and friends in arithmetic
(`docs/REFERENCE.md` in that repository). The lift's `liftAt` needs `cos`.

Pros:

- The lift's platform motion can be written in `.vid`.
- Gear ratios are ordinary arithmetic once the angle exists.
- Authors already know these names from CoScad.

Cons:

- `t` as a sampled time turns the language into a small expression
  language over every frame. That is still first-order, but it is more
  than curves of keys.
- The lift also builds belt marks in Haskell. `sin` and `cos` do not make
  that film fully expressible.
- More builtins mean more reserved names and more error cases.

**Open:** no numeric functions beyond `+ - * /`; CoScad's set; or leave
films like the lift in Haskell.

### A named Haskell plugin

A `.vid` file could name a Haskell module that supplies a mesh, a curve or
a whole `Scene`.

Pros:

- The lift's `beltMarks` and any later procedural mesh stay possible
  without growing the language.
- The interpreter stays small.

Cons:

- A plugin is a Haskell program again, with a second build step.
- Caching, determinism and the mesh cache key become harder.
- A film is no longer one text file plus `.coscad` and `.neomusic`.
- The README's "one program" story gets a plugin search path.

**Open:** no plugins in the first language; or a single documented hook
for a mesh or a curve.

### A generic `vidmaker` interpreter command

`vidmaker render film.vid out.mp4`, with the same `frame` / `frames` /
`--size` / `--cpu` options as `videoMain`.

Pros:

- A new film is a text file, not a new Cabal executable.
- `vidmaker.cabal` currently lists one executable per film
  (`vidmaker-screw`, `vidmaker-lift`).
- Check, stills and render can share one loader.

Cons:

- Paths in the `.vid` file need a rule: relative to the file, or to the
  current directory. Today's examples read `examples/` from the repository
  root (`README.md`).
- Threaded rendering currently depends on the executable's GHC options
  (`-threaded -rtsopts "-with-rtsopts=-N"`). A generic binary must carry
  those options.
- Haskell films still need their own `main` unless the interpreter can
  also load them, which it should not.

**Open:** add the interpreter with the language, or keep per-film
executables that call a `loadVid` library function.

### A `check` command that does not load samples

`vidmaker check film.vid` would parse, resolve names, type-check, and
report length, without opening recordings. NeoMusic's `check` works this
way (`docs/REFERENCE.md` in that repository: `checkDocument` opens no
recording).

Pros:

- A language error is not hidden behind a missing sample pack. The
  architecture review already found that `vidmaker-screw` loads the score
  before it reads its arguments
  (`docs/2026-12-25-ARCHITECTURE-REVIEW.md`, §5.1).
- The lift already renders frames without music.
- CI can check a film without 5 GB of samples.

Cons:

- `beat n` needs the score's tempo map. NeoMusic loads recordings with the
  score (`README.md`, Limits). A check that uses `beat` may still need the
  score file, and possibly a path that can read tempo without audio.
- Mesh compile is expensive (the README measures about 75 s for the screw
  on a first run). Check should parse CoScad without meshing, as
  `coscad validate` does, or it is not a quick check.
- Two loaders (check versus render) can drift, the problem NeoMusic avoids
  by parsing twice with placeholders rather than patching.

**Open:** check parses `.vid` and referenced `.coscad` / `.neomusic` text
only; or check also compiles meshes.

### Narration

Today narration is `START_SECONDS | phrase` lines, spoken by
`tools/voiceover.sh` after the MP4 exists. Phrase times are fixed seconds,
not `beatTime` values.

Pros of leaving narration outside `.vid`:

- The first language stays a picture-and-score language.
- Voiceover already works as a post step.
- Kokoro, `uv` and the model files stay out of the Haskell library.

Cons of leaving it outside:

- Phrase times can drift from camera keys.
- Two files describe one film.

Pros of putting narration in `.vid`:

- One file holds picture, score and spoken lines.
- A phrase could sit on `beat n`.

Cons of putting it in `.vid`:

- The renderer does not mix voice. Encode would grow a second audio path,
  or check would still shell out to the current tools.
- NeoMusic already has sung voices; vidmaker narration is speech over a
  finished mix, a different job.

**Open:** leave narration as the current text format; or add optional
`say` lines later, still mixed after encode.

## 7. What in the current design makes this awkward

- **Scenes are functions of time, and several `Scene` fields are functions
  of direction.** The interpreter must sample curves and build those
  direction functions. That is the main implementation work.
- **Object motion is almost only `spunAbout`.** Both current films can be
  described with spin about z and a move. Anything else needs more
  `Object` transforms in `Vidmaker.Scene`.
- **The lift is not fully in CoScad-plus-scene.** Belt marks, the convex
  hull and the gear ratios live in `examples/lift/Main.hs`. A first
  language can describe the screw completely. The lift needs numeric
  functions, a plugin, or a remaining Haskell `main`.
- **`loadCoscadPart` edits source text.** It works, and it is a brittle
  boundary for named parts.
- **Beat keys need the score's samples** under the current `loadMusic`.
- **`videoSeconds` is not derived from the score.** The language should
  keep picture length and music length as separate headers.
- **World and backdrop are tabulated on the GPU.** Language-level worlds
  must stay cheap and smooth.
- **Vidmaker has no tests today.** A language needs parse, evaluate, and
  "same `Scene` as the Haskell example at a few times" checks before it
  can replace a `Main.hs`.
- **Pins.** The interpreter would compile against the CoScad and NeoMusic
  commits in `cabal.project`. Language work in those repos does not flow
  into vidmaker until the pins move.

## 8. Suggested first slice, if Jack wants to proceed

This slice is a recommendation for a later change, not a decision.

1. Word-only `.vid`, `main` is a `Video`, geometry and music stay in their
   own files.
2. Headers, definitions, `|>`, curves, `beat`, `object` / `spinz` / `move`,
   closed worlds, one continuous shot.
3. Interpreter maps onto the existing `Video` and renderer.
4. Screw study as the first film written in the language; compare frames
   with `examples/screw/Main.hs` at a few times.
5. Leave `then`, dissolves, plugins, narration, `sin` / `cos`, and the
   lift in Haskell until the screw slice is real.

Open choices in section 6 stay open until Jack decides them. A later
intent page can record those decisions without rewriting this one.
