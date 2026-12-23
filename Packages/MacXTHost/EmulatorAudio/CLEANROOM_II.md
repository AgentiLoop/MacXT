# EmulatorAudio — Clean Room II specification

| | |
|---|---|
| Module | `EmulatorAudio` (target in `Packages/MacXTHost/Package.swift`, sources in `EmulatorAudio/Sources/EmulatorAudio/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the files are organised, and what things are called inside them are yours to choose.
   Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.

## 2. What the module is

This is host-side plumbing, not an emulated chip. It has three parts:

- **`SoundBuffer`** — a thread-safe first-in-first-out queue of interleaved 16-bit stereo
  samples at 44.1 kHz. The emulation thread appends what the guest's sound hardware produced;
  the Mac's audio thread pulls float frames out of it. It holds at most one second, starts
  playing only once a short lead has built up, and keeps a tally of frames played, frames of
  silence that interrupted a sound, and frames thrown away because the Mac did not keep up.
- **`SoundPlayer`** — owns an `AVAudioEngine` whose source node renders from a `SoundBuffer`,
  starting the engine when there is sound and pausing it after a few quiet seconds.
- **`ATCFrameCounts`** — a byte filter on the DMA stream from memory to the NeXT DSP. NeXT's
  ATC ("Audio Transform Compression") sound files are decoded by the DSP; each compressed frame
  begins with a count byte that some files leave at 0, which the emulated DSP code mishandles.
  The filter recognises an ATC `.snd` stream and replaces each zero frame count by $FF on its
  way to the DSP. Real hardware passes the bytes unchanged; this is entirely **[compat]**.

A `.snd` (Sun/NeXT) file starts with a 24-byte header of six big-endian 32-bit fields: magic
".snd" ($2E736E64), data location (byte offset of the data), data size, format (19 =
compressed), sample rate, channel count. For compressed data, the data begins with a 20-byte
compression subheader whose second field is the method (2 = ATC); the frames follow it.

## 3. Public interface (fixed)

```swift
import AVFoundation

public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 44_100

    public struct Tally: Equatable, Sendable {
        public var rendered = 0
        public var missing = 0
        public var dropped = 0
        public init(rendered: Int = 0, missing: Int = 0, dropped: Int = 0)
    }

    public static let longestGap = rate / 4          // 11 025 frames

    public init()
    public var isMuted: Bool { get set }
    public var pendingFrames: Int { get }
    public var tally: Tally { get }
    public func append(_ samples: [Int16])
    public func take(frames: Int) -> [Int16]
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int)
}

@MainActor
public final class SoundPlayer {
    public let buffer: SoundBuffer
    public private(set) var failure: String?
    public init(buffer: SoundBuffer)
    public var isRunning: Bool { get }
    public func service(now: TimeInterval = ProcessInfo.processInfo.systemUptime)
    public func stop()
}

public struct ATCFrameCounts {
    public var enabled: Bool
    public init(enabled: Bool = true)
    public mutating func restart()
    public mutating func pass(_ byte: UInt8, sixteenBitWords: Bool) -> UInt8
}
```

## 4. Behaviour

### 4.1 `SoundBuffer`: the queue

Every public member of `SoundBuffer` is atomic with respect to every other (one lock); it may
be appended to from one thread while another renders.

- Capacity: 88 200 samples (one second of stereo). The queue is a sequence of samples, not of
  frames: appends need not contain an even number of samples, and a frame is always "the next
  two samples at the front", wherever they came from.
- `pendingFrames` = queued samples ÷ 2, rounded down.
- `append(s)`:
  - only the **last** min(s.count, 88 200) samples of `s` are kept;
  - if they do not fit, the oldest queued samples are discarded to make room;
  - `tally.dropped` += (discarded queued samples + samples of `s` not kept) ÷ 2, rounded down,
    computed per call; **[compat]** odd leftovers are not carried between calls;
  - the buffer notes that something was appended since the last render (also for an empty
    `s`).
- `take(frames: n)`: removes and returns the oldest min(2n, queued) samples (so an odd queue
  can return an odd count). It touches neither the playing state nor the tally. **[compat]** n
  must be ≥ 0 and 2n must not overflow; otherwise the process traps.

### 4.2 `SoundBuffer`: rendering

`render(left:right:frames: n)` fills n frames into `left` (and `right` if not nil); n ≥ 0
**[compat]** (negative n is not supported). In order:

1. **Start.** If not playing, start playing when the queue holds at least 4 410 samples
   (50 ms), or when it holds anything and nothing was appended since the prior render (a
   short sound plays once the guest stops adding to it). If a gap is open (4.3), add it to
   `tally.missing` and close it.
2. Forget "appended since the last render".
3. a = (playing ? min(n, pendingFrames) : 0) frames are taken from the front.
4. Output, as `Float`, with u = 1/32768 (exactly 2⁻¹⁵):
   - with `right`: left[i] = Float(L)·u, right[i] = Float(R)·u;
   - with `right` nil: left[i] = (Float(L)·u + Float(R)·u) / 2;
   - when `isMuted`, the a frames are taken but written as 0;
   - frames a…n−1 of each given channel are 0.
5. `tally.rendered` += a (muted frames count; they were taken).
6. If a < n, playing stops (the lead must build up again) and the gap rule below applies.

### 4.3 `SoundBuffer`: the gap rule (`tally.missing`)

A gap is silence inside a sound — frames the Mac asked for while the guest's samples were
late. It is either absent or a number of frames no greater than `longestGap`.

When a render ends with a < n, let s = n − a:
- if that render was playing (it played, then ran dry), a new gap of s frames is opened, but
  only if s ≤ `longestGap`; otherwise no gap is open;
- if it was not playing and a gap is open with g frames, the gap becomes g + s if that is
  ≤ `longestGap`, otherwise it is closed without counting;
- if it was not playing and no gap is open, nothing happens (silence before the first sound,
  or after a sound has ended, is never counted).

When playing starts again (step 1) with a gap open, the gap is added to `missing`. A render of
0 frames changes no gap. The result is the same however the silence is split across renders.

### 4.4 `SoundPlayer`

- `init(buffer:)`: builds a 44 100 Hz, 2-channel standard (deinterleaved Float) format. If that
  fails, `failure` = "Could not create the stereo audio format." and nothing is attached.
  Otherwise attaches a source node to the engine's main mixer whose render callback calls
  `buffer.render` with the first channel buffer as `left` and the second (if present) as
  `right`, for the callback's frame count; with no first buffer it does nothing. The callback
  always reports success.
- Everything done to the engine (making it, starting, pausing, stopping) is done on a serial queue,
  in the order asked for; no call here waits for it. (Measured on the main thread before December
  2026: 80 to 200 ms to make the first engine, 10 to 140 ms for a start, 1 to 12 ms for a pause.)
  An engine that could not be made is made at the next start.
- `failure`: why the engine did not start, or could not be made, when last tried; nil once it has
  started.
- `isRunning`: the engine runs or has been asked to, and there is no failure.
- `service(now:)` (called every display refresh): if `buffer.pendingFrames` > 0, forget any
  quiet start time and ask for the engine to be started if it is not running: at once if it was
  not wanted, and after that every 0.25 s, since the Mac stops an engine whose output changes;
  every 5 s while there is a failure. Otherwise, if it is wanted: remember `now` as the quiet start
  time if none is set, and once more than 3 seconds have passed since it, have the engine paused
  and forget the time.
- `stop()`: has the engine stopped, and empties the buffer (takes everything out) at once.

### 4.5 `ATCFrameCounts`

The filter sees every byte DMA moves into the DSP's host port and returns the byte to deliver.
It has three phases: *header*, *frames*, *passive*. It starts in *header* with stream position
0. `restart()` returns to that start state, keeping `enabled`.

`pass(b, sixteenBitWords:)`:
- In *passive* the byte is returned unchanged, and nothing else happens. Only `restart()`
  leaves *passive*.
- Otherwise, if `enabled` is false or `sixteenBitWords` is false (the DSP is not receiving
  16-bit words), the filter becomes *passive* and returns the byte.
- Otherwise the byte is handled at the current stream position p (below), and then p increases
  by one.

**Header phase** (the byte is always returned unchanged). The bytes are collected.
- When 24 have arrived, the header is checked. It is accepted only if magic = $2E736E64,
  format = 19, channels = 1, data location L in 24…1024, and data size S with
  20 ≤ S < $7FFFFFFF. Otherwise → *passive*. The data end is E = L + S (a stream position).
- When L + 20 bytes have arrived (and more than 24), the 32-bit big-endian value at stream
  positions L+4…L+7 (the subheader's method) must be 2, else → *passive*. Otherwise → *frames*,
  with the first frame starting at stream position L + 20.

**Frames phase.** If p ≥ E → *passive* and the byte is returned unchanged. Otherwise let k be p
minus the start of the current frame:
- k = 0: the **count byte**. Remember it; if it is 0, return $FF instead. This is the only
  change the filter ever makes.
- k = 1: the exponent. Above 16 → *passive* (this byte returned unchanged). Exactly 16 means a
  two-byte frame (size 2).
- k = 2…21: twenty bytes, no meaning to the filter.
- k = 22…53: thirty-two presence bytes; count their set bits. After the last, the frame size is
  54 + 2 × ⌈bits / 4⌉.
- Once the size is known, at k = size − 1 (the frame's last byte): if the remembered count is
  non-zero and differs from the size → *passive* (the current byte is still delivered as
  computed); otherwise the next frame starts at p + 1.

Consequences: a frame cut short by the data end still had its zero count replaced; the zeros
padding a DMA buffer past E are never touched; a stream that is not a mono ATC `.snd`, or any
8-bit transfer, passes through unchanged.

## 5. How MacXT uses it

- `Emulator` owns one `SoundBuffer` and hands it to the board as the KMS chip's `sink`
  (`NeXTKMS` appends one array per played DMA buffer). `EmulatorSession` creates a
  `SoundPlayer` for it, calls `service()` on every display refresh, sets `isMuted` from the
  sound switch, calls `stop()` when the machine stops, and shows `tally.missing` and
  `tally.dropped` in the status line when non-zero.
- `DSPBoard` owns one `ATCFrameCounts`, passes every byte DMA sends into the DSP through
  `pass`, with `sixteenBitWords` true only in the DSP's 16-bit DMA mode with packed transfers,
  and calls `restart()` whenever the DSP is started, stopped or reset.

## 6. Test vectors

`render(n)` uses fresh buffers of n floats; "fresh" means appended since the last render.
ATC streams are built as in the package tests: header (location, size = frames + 20, format,
22050 Hz, channels), zero padding to the location, subheader 512 / method / 0 / 1024 / 0, then
frames. `frame(bits, exponent = 7, count = 0)` = [count, exponent] + 20 × $11 + 32 presence
bytes holding `bits` set bits + 2·⌈bits/4⌉ × $73. Results list changed stream offsets.

| # | Steps | Expected |
|---|---|---|
| 1 | `rate`, `longestGap`, `Tally()` == `Tally(rendered: 0, missing: 0, dropped: 0)` | 44 100, 11 025, true |
| 2 | append [1,2,3,4,5,6]; take 2; pending; take 5; take 1 | [1,2,3,4]; 1; [5,6]; []; tally all 0 |
| 3 | append [1,2,3]; pending; take 2 | 1; [1,2,3] |
| 4 | append 88 200 × 1, then [7,8,9]; dropped; pending; take 1 | 1; 44 100; [1,1] |
| 5 | then append 88 205 × 2 | dropped 44 102; pending 44 100 |
| 6 | append [16384, −16384, 8192, 0]; render 3 (fresh); render 3 | all zeros, rendered 0; then left [0.5, 0.25, 0], right [−0.5, 0, 0], rendered 2, pending 0 |
| 7 | append 4 410 × 16384; render 2 | left [0.5, 0.5] at once; pending 2 203 |
| 8 | append 4 408 × 16384; render 2 | zeros (below the lead, fresh); pending 2 204 |
| 9 | append [16384, 8192, −16384, 4096]; render 0; render 3 mono | [0.375, −0.1875, 0] |
| 10 | muted; append 4 410 × 100; render 4 | both channels zero; pending 2 201; rendered 4 |
| 11 | append 4 410 × 1; render 2 305; render 50; append 4 410 × 1; render 10 | after first: rendered 2 205; finally rendered 2 215, missing 150 |
| 12 | append 4 410; render 2 205 + 11 026; append 4 410; render 10 | missing 0 (first tail longer than the longest gap) |
| 13 | as 12 with 2 205 + 11 025 | missing 11 025 |
| 14 | render 500 on an empty buffer; append 4 410; render 10 | rendered 10, missing 0 |
| 15 | append [32767, 32767], append [−32768, −32768]; render 0; render 2 | left and right [0.9999695, −1.0] |
| 16 | `take(frames: −1)` | traps |
| 17 | ATC: frames = frame(5) + [0,16] + frame(0) + frame(256, exponent 3), location 28 | {48, 106, 108, 162} → $FF |
| 18 | frame(9, count 60) + [2,16] + frame(1, count 56) | no change |
| 19 | frame(5) with method 1; with format 20; with 2 channels | no change each |
| 20 | frame(4, exponent 17) + frame(4); frame(4, count 99) + frame(4) | {48}; no change |
| 21 | frame(2) at location 40; at 1025; at 1024 | {60}; none; {1044} |
| 22 | frame(5) with `sixteenBitWords` false; with `enabled` false | no change; no change |
| 23 | frame(0) + frame(0) with size 20 + 54; frame(0) with size 19 | {48} only; none |
| 24 | [2,16] + [0,16] + [5,16] + [0,16] | {50} only (the count 5 makes it passive) |
| 25 | pass $2E (16-bit), then $73 with `sixteenBitWords` false, then a whole frame(3) stream | $73 returned; no change in the stream (passive); after `restart()`: {48}, `enabled` still true |
| 26 | package test `atcAllPresenceCountsAndStreamEnd` | for every bits 0…256 the zero counts at 44 and 44 + 2·size change, nothing else |

## 7. Not modelled

Audio device selection, sample-rate conversion, latency compensation, sound input, volume
(done by the KMS chip), and ATC decoding itself (done by the guest's DSP code). Overflow of the
tally counters over very long runs is not handled.
