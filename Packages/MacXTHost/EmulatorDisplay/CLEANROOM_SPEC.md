# EmulatorDisplay — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTHost/EmulatorDisplay/` (library product `EmulatorDisplay`):
the Metal presenter that shows the guest screen's RGBA picture in an `MTKView`, the frame gate
that keeps it from piling frames onto the GPU, the drawing counters, and two watchdog
decision machines (picture standing still, main thread not answering).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading every source and test file of the package (MacXT HEAD
3282e3f). No hardware is modelled here; everything is host presentation policy. The time
constants (1 s, 0.5 s, 32 s, 5 s) are emulator choices, marked **[compat]** where they shape
behaviour.

Notation: times are seconds of host uptime (Double).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `EmulatorDisplay` and test target `EmulatorDisplayTests` of `Packages/MacXTHost/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/EmulatorDisplay/MetalDisplay.swift` | 176 | `MetalDisplay` (MTKView delegate: aspect-fit draw, offscreen render), `DisplayError`. |
| `Sources/EmulatorDisplay/PictureMemory.swift` | 94 | `PictureFormat`; `PictureLayout`, which checks an upload; `PictureMemory`, the picture in memory the GPU reads. |
| `Sources/EmulatorDisplay/FrameGate.swift` | 82 | `FrameGate`, `DrawingStages`. |
| `Sources/EmulatorDisplay/DisplayWatchdog.swift` | 67 | `DisplayWatchdog` and `MainThreadPulse` — pure state machines. |
| `Tests/EmulatorDisplayTests/DisplayTests.swift` | 155 | Swift Testing; see Part 4. |
| `Tests/EmulatorDisplayTests/PictureMemoryTests.swift` | 58 | Frames keep their picture; two places are enough; sizes that cannot be. |
| `Tests/EmulatorDisplayTests/DisplayWatchdogTests.swift` | 41 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

### 2.1 `@MainActor open class MetalDisplay: NSObject, MTKViewDelegate`

| Member | Behaviour |
|---|---|
| `let device: any MTLDevice` | |
| `init(device:, width:, height:) throws` | 3.1. |
| `var onRefresh: (() -> Void)?` | Called once per draw that passes the gate, before deciding to draw; the consumer uploads the next picture there. |
| `private(set) var failure: String?` | Description of the last encode error; nil after a successful commit. |
| `var stages: DrawingStages` | The display's own counters merged with the gate's (`gate.adding(to:)`). |
| `var hasUnshownPicture: Bool` | A redraw is pending. |
| `func upload(_ pixels: [UInt8], width: Int, height: Int)` | 3.2, as format `rgba` with rows width × 4 bytes apart. |
| `func upload(_ bytes: [UInt8], format: PictureFormat, width: Int, height: Int, rowBytes: Int)` | 3.2. |
| `func mtkView(_:drawableSizeWillChange:)` | Marks a redraw pending. |
| `func draw(in view: MTKView)` | 3.3. |
| `func renderOffscreen(width: Int, height: Int) throws -> [UInt8]` | 3.4. |

### 2.2 `public enum DisplayError: Error { case resource(String) }`

### 2.2.1 `public enum PictureFormat: UInt32, Sendable`

How the bytes of an uploaded picture stand for its pixels. `func rowBytes(width:) -> Int` =
bytes a row of that many pixels takes with no gap after it.

| Case (raw value) | Bytes | Pixel | Texture |
|---|---|---|---|
| `rgba` (0) | 4 a pixel | red, green, blue, alpha as given | RGBA8 unorm, one texel a pixel |
| `rgbx` (1) | 4 a pixel | red, green, blue; the fourth byte is ignored, alpha 255 | RGBA8 unorm |
| `rgb444` (2) | 2 a pixel | first byte RRRRGGGG, second BBBBxxxx; each nibble n is the level n × 17; alpha 255 | RG8 unorm |
| `gray2` (3) | 1 for 4 pixels (a row of w pixels takes ceil(w / 4)) | 2 bits a pixel from the byte's top bits down; level n is the shade 255 − n × 85 in all three colours; alpha 255 | R8 unorm, one texel for 4 pixels |

### 2.3 `public final class FrameGate: @unchecked Sendable`

`init()`, `var stalledFrames: Int`, `func adding(to: DrawingStages) -> DrawingStages`,
`func isOpen(now: Double) -> Bool`, `func committed(now: Double) -> Int`,
`func completed(_ number: Int, error: String? = nil)`, `func starved(now: Double)`. All
members take one lock (Metal reports completion on its own thread). See 3.5.

### 2.4 `public struct DrawingStages: Equatable, Sendable`

Stored `Int` counters (all default 0) `draws, gateClosed, noDrawable, noPass, failed,
committed, finished, errors, givenUp`, and `lastError: String?` (nil); memberwise init with
those defaults in that order. `description` (not a protocol conformance):
"draw called D | last frame still out G | no drawable N | no render pass P | setup failed F |
committed C | finished X | finished with an error E | given up U" followed by
" | last error: TEXT" when lastError is set.

### 2.5 `public struct DisplayWatchdog`

`init()`; `enum Event: Equatable { case frozen, unseen, recovered(after: Double) }`;
`static let patience = 5.0`; `mutating func check(behind: Bool, inSight: Bool, now: Double)
-> Event?` (3.6).

### 2.6 `public struct MainThreadPulse`

`init()`; `enum Step: Equatable { case ask, wait, silent(Double) }`;
`mutating func tick(now: Double) -> Step`; `mutating func answered(now: Double) -> Double?`
(3.7).

---

## Part 3 — Detailed behaviour

### 3.1 MetalDisplay init

1. Make a command queue (failure → `resource("command queue")`).
2. Compile a Metal library from source with: a vertex function `screenVertex` producing one
   full-screen triangle from vertex ids 0–2 at clip positions (−1,−1), (3,−1), (−1,3) with
   texture coordinates u = (x + 1) / 2, v = (1 − y) / 2 (so the image's top row is at the
   top); a fragment function `screenFragment` that is given the picture's format, width and
   height in pixels and returns, for `rgba`, texture 0 sampled with normalized coordinates,
   clamp-to-edge, **nearest** filtering (no smoothing of guest pixels); for `rgbx` the same
   with alpha 1; for `rgb444` and `gray2` the pixel x = min(floor(u × width), width − 1),
   y = min(floor(v × height), height − 1) read from the texture without filtering (texel x for
   `rgb444`, texel x / 4 for `gray2`) and taken apart as 2.2.1 says, a texture component c
   standing for the byte floor(c × 255 + 0.5). Compile errors throw.
3. Render pipeline with those functions, colour attachment 0 in BGRA8 unorm.
4. Picture memory: a buffer the processor and the GPU share, the rows packed (failure →
   `resource("framebuffer texture")`). Since December 2026 there is no texture: the shader
   loads each pixel from the buffer in one piece, 4, 2 or 1 bytes, and takes it apart. Where the
   text below says texture, read this memory. (`CLEANROOM_II.md` 4.3 has the rule for frames
   under way.)
5. Upload an all-white picture (every byte 255).
6. Observe workspace "screens did wake" and application "did change screen parameters"
   notifications; each marks a redraw pending.

Initial state: redraw pending, no failure, counters zero, a fresh FrameGate.

### 3.2 upload(bytes, format, width, height, rowBytes)

Rows top to bottom, each beginning rowBytes after the one before; row := format.rowBytes(width).
Nothing happens (picture unchanged, no redraw) unless width > 0, height > 0, rowBytes ≥ row and
bytes.count ≥ (height − 1) × rowBytes + row: the last row need not be followed by the gap. If
the format's texture kind or the size differs from the texture's, make a new texture (failure
→ return silently, picture unchanged); a frame on the GPU keeps the old texture. Remember
format, width and height for drawing; mark a redraw pending. Copy the rows into the texture
without their gaps: all of them at once when bytes.count ≥ height × rowBytes, else all but the
last at once and the last by itself, so that no byte past the end of `bytes` is read.

### 3.3 draw(in view) — once per display refresh

1. draws += 1.
2. If the gate is not open at now: gateClosed += 1; return.
3. Call onRefresh.
4. No redraw pending → return (unchanged pictures are not re-presented).
5. asked := now. Ask the view for its current drawable. None: noDrawable += 1; if more than
   0.5 s passed while asking (the layer blocked waiting for one), gate.starved(now); return.
6. No current render pass descriptor: noPass += 1; return.
7. Encode (3.4 encode) for the drawable's size; present the drawable; add a completion handler
   that calls gate.completed(frame number, error description if the command buffer has an
   error) where the number is gate.committed(now: asked); commit. committed += 1; redraw
   pending := false; failure := nil.
8. Encoding throws: failed += 1; failure := description; the redraw stays pending (retried at
   the next refresh).

**encode(pass, width, height)**: make a command buffer and a render encoder (failure →
`resource("render encoder")`). scale := min(width / picture width, height / picture height)
(the picture's size in pixels, which for `gray2` is not the texture's); viewport of picture
size × scale centred in the target (aspect-fit, letterboxed by the pass's clear colour), depth
0–1. Bind the pipeline, the texture and the picture's format, width and height; draw 3 vertices
as triangles; end.
Never waits for the GPU.

### 3.4 renderOffscreen(width, height)

Make a BGRA8 shared render-target texture (failure → `resource("test render target")`); a pass
that clears to opaque black and stores; encode as above; commit and wait; a command error is
thrown; read back width × height × 4 bytes (BGRA order) and return them. Same pipeline as the
window, for GPU tests without a desktop.

### 3.5 FrameGate **[compat]**

State: frame (last committed number), forgotten (highest number no longer waited for), waiting
count, since (commit time of the last frame), closedUntil (0), holdOff (1.0), stalled,
finished, errors, lastError.

- isOpen(now): now < closedUntil → false. waiting = 0 → true. now − since < 1 → false.
  Otherwise give up: stalled += waiting; forgotten := frame; waiting := 0; true.
- committed(now): frame += 1; waiting += 1; since := now; return frame.
- completed(n, error): if n > forgotten: waiting −= 1. holdOff := 1. finished += 1. With an
  error: errors += 1, lastError := error. (A late completion of a given-up frame is counted
  as finished but does not change waiting.)
- starved(now): closedUntil := now + holdOff; holdOff := min(2 × holdOff, 32). (1, 2, 4, … 32 s
  until a frame completes.)
- adding(to stages): copy with finished, errors, givenUp := stalled, lastError replaced by the
  gate's values.
- stalledFrames: stalled.

### 3.6 DisplayWatchdog.check(behind, inSight, now)

Asked once a second; behind = the machine has a picture to show and none was presented since
the prior check. State: behindSince (optional), stateSince, inSight, told, toldAny.

- behind false: result := recovered(after: now − behindSince) if behindSince is set and
  anything was reported since falling behind, else nil. Then behindSince := nil, toldAny :=
  false.
- behind true and (behindSince is nil, or inSight differs from the stored value): set
  behindSince := now if it was nil; store inSight; stateSince := now; told := false; nil.
- Otherwise: if already told in this state or now − stateSince < 5 → nil. Else told := true,
  toldAny := true; return frozen if in sight, unseen if not.

So each state (in sight / out of sight) is reported once after 5 s of continuous standing
still, and recovery is reported only if something was reported, measured from when it first
fell behind.

### 3.7 MainThreadPulse

State: asked time (optional), told.
- tick(now): no question outstanding → asked := now, return ask. If told, or now − asked < 5
  → wait. Else told := true, return silent(now − asked).
- answered(now): result := now − asked if told (and asked set), else nil. Then clear asked and
  told.

---

## Part 4 — Test files

| Test | Behaviour pinned |
|---|---|
| `frameGateTimeoutAndLateCompletion` | A frame not completed within 1 s is given up; a late completion of it doesn't open the gate for the next; counts finished 2, errors 1, givenUp 1, lastError "late". |
| `frameGateBacksOffAfterDrawableStarvation` | Starvation closes the gate for 1 s, then 2 s; a completed frame resets the hold-off to 1 s. |
| `rendererUploadsAndResizesRGBA` | (Needs a Metal device.) RGBA red/green pixels render to BGRA bytes; a 1×1 re-upload resizes the texture. |
| `rendererTurnsGuestVideoMemoryIntoColours` | (Needs a Metal device.) Exact rendered bytes for `rgb444`, `gray2` (a width that is not a multiple of 4), `rgbx` and `rgba`; `rowBytes(width:)`. |
| `rendererSkipsTheGapBetweenRowsOfVideoMemory` | (Needs a Metal device.) Rows 6 bytes apart of 4 shown, with and without the last gap; too few bytes, rows closer than their length and an empty picture change nothing; a 4 × 2 enlargement in a wider target is blocks with black at the sides. |
| `frameGateCountsWhatMetalReports` | finished/errors/lastError counting with no give-ups. |
| `displayWatchdogReportsAPictureThatStandsStillOnce` | Short waits no report; frozen at exactly 5 s; one report only; recovered(after: 50); nothing afterwards. |
| `displayWatchdogTellsAWindowOutOfSightFromOneInSight` | unseen after 5 s out of sight; reported once; coming into sight restarts the 5 s, then frozen; recovery measured from the first fall-behind. |
| `mainThreadPulseReportsAQuestionThatWaitsOnce` | ask / wait / silent(5) once / answered 8; a prompt answer reports nil. |

## Part 5 — Not modelled
Guest video hardware (the consumer supplies RGBA or bytes in one of the 2.2.1 formats), colour management, scaling filters other
than nearest, HDR, multiple windows sharing one texture.
