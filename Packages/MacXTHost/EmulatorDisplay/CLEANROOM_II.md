# EmulatorDisplay — Clean Room II specification

| | |
|---|---|
| Module | `EmulatorDisplay` (target in `Packages/MacXTHost/Package.swift`, sources in `EmulatorDisplay/Sources/EmulatorDisplay/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the platform facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the files are organised, what the Metal shader functions are called and what things
   are called inside the module are yours to choose. Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, the app tests listed
   in section 5 and the headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not anything Metal or AppKit requires.
   Reproduce them.

## 2. What the component is

The emulator produces a picture of the guest's screen many times a second. This module puts
that picture into a window on the Mac and keeps an eye on whether it actually gets there.

It has three parts:

- **A Metal presenter.** It is the delegate of an `MTKView`. It keeps
  the most recent picture in memory the GPU reads and, on each display refresh, draws it into the view,
  scaled to fit while keeping its shape (letterboxed), with nearest-pixel sampling so guest
  pixels stay sharp. The picture can be handed over either as ready-made RGBA or as the
  guest's video memory exactly as it lies in RAM (2-bit grey or 12-bit colour, with gaps
  between rows); the GPU unpacks the guest formats while drawing, so the CPU never converts.
  An off-screen render path draws into a plain texture and reads the bytes back, so tests can
  check exact output without a window.
- **A frame gate.** Metal can only queue so many frames; a frame that never completes, or a
  layer that has run out of drawables, would otherwise make the app pile up work or stall
  the main thread. The gate allows at most one frame in flight, gives up on a frame after one
  second, and backs off exponentially when drawables run out.
- **Two watchdogs.** Small pure state machines, fed once a second by the app: one decides when
  to report "the picture has stopped reaching the screen" (distinguishing a window in sight
  from one hidden or on a sleeping display), the other decides when to report that the main
  thread has stopped answering.

All time values given to this module are seconds of host uptime as `Double`.

## 3. Public interface (fixed)

```swift
import AppKit
import MetalKit

public enum DisplayError: Error {
    case resource(String)
}

public struct DrawingStages: Equatable, Sendable {
    public var draws: Int
    public var gateClosed: Int
    public var noDrawable: Int
    public var noPass: Int
    public var failed: Int
    public var committed: Int
    public var finished: Int
    public var errors: Int
    public var givenUp: Int
    public var lastError: String?
    public init(draws: Int = 0, gateClosed: Int = 0, noDrawable: Int = 0, noPass: Int = 0, failed: Int = 0,
                committed: Int = 0, finished: Int = 0, errors: Int = 0, givenUp: Int = 0, lastError: String? = nil)
    public var description: String          // a plain property, not CustomStringConvertible
}

public final class FrameGate: @unchecked Sendable {
    public init()
    public var stalledFrames: Int { get }
    public func adding(to stages: DrawingStages) -> DrawingStages
    public func isOpen(now: Double) -> Bool
    public func committed(now: Double) -> Int
    public func completed(_ number: Int, error: String? = nil)
    public func starved(now: Double)
}

public enum PictureFormat: UInt32, Sendable {
    case rgba       // 0
    case rgbx       // 1
    case rgb444     // 2
    case gray2      // 3
    public func rowBytes(width: Int) -> Int
}

@MainActor
open class MetalDisplay: NSObject, MTKViewDelegate {
    public let device: any MTLDevice
    public var onRefresh: (() -> Void)?
    public private(set) var failure: String?
    public private(set) var hasUnshownPicture: Bool          // true at creation
    public var stages: DrawingStages { get }
    public init(device: any MTLDevice, width: Int, height: Int) throws
    public func upload(_ pixels: [UInt8], width: Int, height: Int)
    public func upload(_ bytes: [UInt8], format: PictureFormat, width: Int, height: Int, rowBytes: Int)
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize)
    public func draw(in view: MTKView)
    public func renderOffscreen(width: Int, height: Int) throws -> [UInt8]
}

public struct DisplayWatchdog {
    public enum Event: Equatable {
        case frozen, unseen
        case recovered(after: Double)
    }
    public static let patience = 5.0
    public init()
    public mutating func check(behind: Bool, inSight: Bool, now: Double) -> Event?
}

public struct MainThreadPulse {
    public enum Step: Equatable {
        case ask, wait
        case silent(Double)
    }
    public init()
    public mutating func tick(now: Double) -> Step
    public mutating func answered(now: Double) -> Double?
}
```

`MetalDisplay` is subclassed outside the module (it must stay `open`, and its designated
initialiser and both `upload` overloads must be callable through `super`). Nothing in the
module is used through `@testable import`.

## 4. Behaviour

### 4.1 Picture formats

A picture is `width` × `height` pixels, rows top to bottom. In the byte buffer each row starts
`rowBytes` after the prior one; the bytes after a row's pixels and before the next row (the
gap) are never looked at.

| Format | Bytes for a row of w pixels (`rowBytes(width:)`) | One pixel | Shown as |
|---|---|---|---|
| `rgba` | 4·w | bytes R, G, B, A | exactly those four values, alpha included |
| `rgbx` | 4·w | bytes R, G, B, and one ignored byte | R, G, B, alpha 255 |
| `rgb444` | 2·w | first byte: red in the high nibble, green in the low nibble; second byte: blue in the high nibble, low nibble ignored | each nibble n becomes the level 17·n; alpha 255 |
| `gray2` | ⌈w / 4⌉ | 2 bits; the first pixel of a byte is in bits 7–6, the fourth in bits 1–0 | value n becomes the grey 255 − 85·n in all three channels (0 white, 3 black); alpha 255 |

`rowBytes(width:)` for zero or negative widths follows the same integer formula (it is only
used with positive widths).

### 4.2 Creating a presenter

`init(device:width:height:)`:
- needs a command queue from the device, else throws `DisplayError.resource("command queue")`;
- builds its render pipeline (colour attachment in BGRA8 unorm); a shader or pipeline error is
  thrown as Metal reports it;
- needs memory for a picture of `width` × `height`, else throws
  `DisplayError.resource("framebuffer texture")` (a zero size fails this way);
- then holds an opaque **black** picture of `width` × `height` (as if all-zero `rgbx` bytes
  had been uploaded), `hasUnshownPicture` true, `failure` nil, all counters zero, a fresh gate.
  **[compat]**
- It listens for the workspace's "screens did wake" notification and the application's "did
  change screen parameters" notification; either sets `hasUnshownPicture`. The observers are
  removed when the presenter goes away.

### 4.3 Uploading

`upload(_:format:width:height:rowBytes:)` either replaces the whole picture or does nothing at
all. It does nothing (picture, format, size and `hasUnshownPicture` unchanged) unless every
one of these holds, all computed without overflow for any `Int` arguments:

- `width` > 0, `height` > 0, `rowBytes` > 0;
- `width` and `height` are each at most `UInt32.max`;
- the buffer holds at least one row: `bytes.count` ≥ R, where R = `format.rowBytes(width:)`;
- `rowBytes` ≥ R;
- the last row fits: (`height` − 1) · `rowBytes` + R ≤ `bytes.count`. The last row need not be
  followed by a gap; a `rowBytes` too large for any row after the first is fine when
  `height` is 1 (even `Int.max`).

When it proceeds it takes the pixels of every row (skipping gaps, reading no byte at or past
`bytes.count`), makes them the current picture with this format and size, and sets
`hasUnshownPicture`. If there is no memory for a new format or size, nothing
changes. A frame already submitted keeps drawing what it had.

How (since December 2026): there are at most two buffers shared with the GPU, each with the last
frame that reads it. A picture is copied, whole and with its rows packed, into the one shown last
if that frame has completed or failed, else into the other if that is free and large enough, else
into a new one that takes the other's place. (Looking for the rows that differ was measured to take
as long as copying them all.)

`upload(_ pixels:width:height:)` is the RGBA shortcut: it does nothing unless `width` > 0 and
`width` ≤ `pixels.count` / 4 (integer division); otherwise it behaves exactly as the general
upload with format `rgba` and `rowBytes` = 4 · `width` (so the height check happens there).

### 4.4 Drawing

The picture is drawn into a target of W × H pixels as follows: scale s = min(W / pw, H / ph)
with pw, ph the picture's size in pixels (not texels); the drawn area is pw·s × ph·s, centred
(origin ((W − pw·s) / 2, (H − ph·s) / 2), fractions allowed); outside it the target keeps its
clear colour. Each target pixel inside the area shows the picture pixel it falls on (nearest
neighbour, edges clamped). Colours are then as section 4.1 says. The target is BGRA, so
`renderOffscreen` returns bytes in the order B, G, R, A.

`renderOffscreen(width:height:)` creates a BGRA8 target of that size (failure throws
`DisplayError.resource("test render target")`), clears it to opaque black, draws as above,
waits for the GPU, throws the command buffer's error if it has one, and returns
`width · height · 4` bytes, top row first. It changes no state and no counter.

`draw(in:)` is called by the view once per display refresh, on the main thread:

1. `draws` += 1.
2. If the gate is not open at the current uptime: `gateClosed` += 1, stop.
3. Call `onRefresh` (the consumer uploads its newest picture there).
4. If `hasUnshownPicture` is false, stop. An unchanged picture is not presented again.
5. Note the uptime t, ask the view for its current drawable. If there is none:
   `noDrawable` += 1; if more than 0.5 s passed while asking, tell the gate it was starved at
   the current uptime; stop. **[compat]**
6. If the view has no current render pass descriptor: `noPass` += 1, stop.
7. Encode the draw for the drawable's texture size; if that throws: `failed` += 1, `failure`
   := the error's description, stop (the picture stays unshown and is retried next refresh).
8. Present the drawable, register the frame with the gate as committed at t (keep the number
   it returns), arrange for the gate to hear `completed(number, error:)` when the GPU finishes
   (with the command buffer error's description, if any), commit. Then `committed` += 1,
   `hasUnshownPicture` := false, `failure` := nil.

`draw` never waits for the GPU. `mtkView(_:drawableSizeWillChange:)` sets `hasUnshownPicture`.

`stages` returns the presenter's own counters with `finished`, `errors`, `givenUp` and
`lastError` replaced by the gate's (see `adding(to:)`).

### 4.5 The frame gate

All methods are safe to call from any thread (completion arrives on a Metal thread); each is
atomic with respect to the others.

The gate remembers: the number of the newest committed frame (starts 0), the highest number it
has stopped waiting for (starts 0), a count of frames outstanding (starts 0), the time of the
newest commit, a "closed until" time (starts 0), a back-off interval (starts 1 s), and the
totals finished, failed, given up, and the last error text.

- `committed(now:)`: numbers frames 1, 2, 3, …; returns the new number; outstanding += 1; the
  newest commit time becomes `now`.
- `isOpen(now:)`:
  - `now` < closed-until → false;
  - nothing outstanding → true;
  - less than 1 s since the newest commit → false; **[compat]**
  - otherwise give up: the outstanding count is added to "given up", outstanding becomes 0,
    every frame numbered up to the newest is no longer waited for; → true.
- `completed(number, error:)`: if `number` is above the highest no-longer-waited-for number,
  outstanding −= 1 (a late completion of an abandoned frame does not free the slot of a newer
  frame). In every case: back-off resets to 1 s, finished += 1, and with an error text failed
  += 1 and last error := that text. The outstanding count is a plain counter: completing a
  number that was never committed still decrements it, and a negative count is later "given
  up" as a negative amount after the 1 s timeout (vector 7). **[compat]**
- `starved(now:)`: closed-until := `now` + back-off; back-off := min(2 × back-off, 32 s). So
  successive starvations close the gate for 1, 2, 4, 8, 16, 32, 32, … seconds until some frame
  completes. **[compat]**
- `stalledFrames`: the given-up total.
- `adding(to:)`: a copy of the argument with `finished`, `errors`, `givenUp`, `lastError` set
  to the gate's totals and last error (nil if none); other fields untouched.

### 4.6 DrawingStages.description

The nine counters in declaration order, each as label, one space, decimal value, joined by
`" | "`. Labels: `draw called`, `last frame still out`, `no drawable`, `no render pass`,
`setup failed`, `committed`, `finished`, `finished with an error`, `given up`. When
`lastError` is set, `" | last error: "` and the text follow. Equality compares all ten fields.

### 4.7 DisplayWatchdog

Asked about once a second. `behind` means "the machine has a picture that has not been shown
since the prior check"; `inSight` means the window can be seen (visible, not occluded, not
minimised, display awake).

The watchdog tracks one *stall*: the time it began, the current *stretch* (a run of checks with
the same `inSight`, and when that stretch began), whether this stretch has been reported, and
whether anything at all was reported in this stall.

- `behind` false: the stall ends. Return `.recovered(after: now − stall start)` if a stall
  existed and something was reported during it; otherwise nil.
- `behind` true and no stall yet: a stall and a stretch begin at `now`; return nil.
- `behind` true and `inSight` differs from the current stretch: a new stretch begins at `now`
  (unreported); the stall's start and its "reported anything" flag are kept; return nil.
- `behind` true, same stretch: if this stretch was already reported, or less than `patience`
  (5 s) has passed since the stretch began, nil. Otherwise mark it reported and return
  `.frozen` when in sight, `.unseen` when not.

So each stretch is reported at most once, exactly when it reaches 5 s, and the recovery time
is measured from the first check that fell behind. **[compat]**

### 4.8 MainThreadPulse

A watcher thread calls `tick` about once a second and, when told `.ask`, posts a question to
the main thread, which calls `answered` when it runs.

- No question pending: a question becomes pending since `now`; return `.ask`.
- A question pending and already complained about: `.wait`.
- A question pending since s, not complained about: if `now` − s ≥ 5 s, mark it complained
  about and return `.silent(now − s)`; else `.wait`.
- `answered(now:)`: returns `now` − s if a question was pending and had been complained about,
  else nil; either way no question is pending afterwards.

## 5. How MacXT uses it

- `MacXTCore.MetalDisplay` subclasses `EmulatorDisplay.MetalDisplay`, calling
  `super.init(device:width:height:)` with the standard screen size, and uploads through
  `super.upload(_:format:width:height:rowBytes:)`: the CPU board's video memory as `gray2`
  (mono) or `rgb444` (colour) with a row pitch from `PictureFormat.rowBytes(width:)` of the
  board's line length, NeXTdimension memory as `rgbx`, a 1 × 1 black `rgbx` picture to blank.
  It checks for short buffers and all-white frames itself before uploading.
- `EmulatorSession` creates the presenter with the system default device (throwing
  `DisplayError.resource("no Metal device")` itself when there is none), sets `onRefresh`, and
  makes it the delegate of the guest `MTKView` (BGRA8, 120 fps preferred, black clear colour).
- `SessionDisplayWatch` reads `stages` and `hasUnshownPicture` once a second, logs
  `DrawingStages.description`, reports changes of `givenUp` and `errors`, and feeds
  `DisplayWatchdog.check`; it uses `DisplayWatchdog.patience` (as whole seconds) in messages.
- `MainThreadWatch` drives a `MainThreadPulse` from a background timer.
- App tests: `Tests/MacXTTests/FrameGateTests.swift` (gate timing, `stalledFrames`),
  `GuestPictureTests`, `MacXTTests`, `MemoryWriteFunctionTests` and `ZZColorExploreTests`
  (exact bytes of `renderOffscreen` through the subclass), and
  `Packages/MacXTCore/Tests/MacXTCoreTests/WhiteFrameTests.swift` (`PictureFormat` and
  `rowBytes(width:)`).

## 6. Test vectors

All verified against the checkpoint build. Times are seconds. Render outputs are BGRA bytes in
hex, row by row.

| # | Steps | Expected |
|---|---|---|
| 1 | `rowBytes(width:)` for widths 1, 3, 4, 5, 1120 | rgba and rgbx: 4, 12, 16, 20, 4480; rgb444: 2, 6, 8, 10, 2240; gray2: 1, 1, 1, 2, 280 |
| 2 | new gate; `committed(now: 10)`; `isOpen` at 10.5, 10.999, 11.0; then `stalledFrames` | returns 1; false, false, true; 1 |
| 3 | after 2: `committed(now: 11)`; `completed(1, error: "late")`; `isOpen(11.2)`; `completed(2)`; `isOpen(11.2)`; `adding(to: DrawingStages(draws: 3, committed: 2))` | 2; false; true; draws 3, committed 2, finished 2, errors 1, givenUp 1, lastError "late", others 0 |
| 4 | new gate; repeat eight times: `starved(now: t)`, measure how long until `isOpen`, continue from there | 1, 2, 4, 8, 16, 32, 32, 32 s; then a committed-and-completed frame and `starved(now: t)`: closed at t + 0.99, open at t + 1 |
| 5 | `DrawingStages(draws: 1, gateClosed: 2, noDrawable: 3, noPass: 4, failed: 5, committed: 6, finished: 7, errors: 8, givenUp: 9, lastError: "boom").description` | `draw called 1 \| last frame still out 2 \| no drawable 3 \| no render pass 4 \| setup failed 5 \| committed 6 \| finished 7 \| finished with an error 8 \| given up 9 \| last error: boom` |
| 6 | watchdog, (behind, inSight, now): (T,T,0) (T,T,4.9) (T,T,5) (T,T,9) (T,F,10) (T,F,14.9) (T,F,15) (T,T,16) (T,T,21) (F,T,30) (F,T,31) | nil, nil, frozen, nil, nil, nil, unseen, nil, frozen, recovered(after: 30), nil |
| 7 | new gate; `completed(5)`; `isOpen` at 0, 0.5, 2; `stalledFrames`; `isOpen(3)`; `adding(to: DrawingStages()).finished` | false, false, true; −1; true; 1 |
| 8 | pulse: `tick` 0, 4.99, 5, 6; `answered` 7, 8; `tick` 9; `answered` 9.5 | ask, wait, silent(5.0), wait; 7.0, nil; ask; nil |
| 9 | watchdog: (T,T,0) then (F,T,3) | nil, nil (nothing was reported, so no recovery) |
| 10 | `MetalDisplay(width: 2, height: 2)`; `renderOffscreen(2, 1)`; `hasUnshownPicture` | `00 00 00 FF 00 00 00 FF`; true |
| 11 | upload `12 3F AB C0` as rgb444, 2 × 1, rowBytes 4; render 2 × 1 | `33 22 11 FF CC BB AA FF` |
| 12 | upload `E4` (levels 3, 2, 1, 0) as gray2, 3 × 1, rowBytes 1; render 3 × 1 | `00 00 00 FF 55 55 55 FF AA AA AA FF` |
| 13 | upload `01 02 03 04 05 06 07 08` as rgba, 1 × 2, rowBytes 4; render 3 × 2 | row 0 `00 00 00 FF 03 02 01 04 00 00 00 FF`; row 1 `00 00 00 FF 07 06 05 08 00 00 00 FF` |
| 14 | after 13: upload 7 bytes as rgba 1 × 2 rowBytes 4; then `upload([FF 00 00 FF], width: 2, height: 1)`; render 1 × 2 | both ignored: `03 02 01 04`, `07 06 05 08` |
| 15 | upload `0A 14 1E 00 EE EE EE EE 28 32 3C 00` as rgbx, 1 × 2, rowBytes 8 (no final gap); render 1 × 2 | `1E 14 0A FF`, `3C 32 28 FF` |
| 16 | upload red, blue as rgba 2 × 1; render 4 × 4 | rows 0 and 3 black; rows 1 and 2 `00 00 FF FF 00 00 FF FF FF 00 00 FF FF 00 00 FF` |
| 17 | fresh 2 × 2 presenter; upload `12 3F AB C0` as rgb444, 2 × 1, rowBytes 2 (shorter than the 4-byte row); render 2 × 1 | ignored: `00 00 00 FF 00 00 00 FF` |

## 7. Not modelled

Colour management and colour spaces (bytes go to the BGRA8 target unconverted), filters other
than nearest neighbour, HDR, more than one picture per presenter, any guest video hardware
(the consumer hands over memory), and timing of the display link itself.
