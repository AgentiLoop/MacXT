# EmulatorAudio — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTHost/EmulatorAudio/` (library product `EmulatorAudio`): the
host-side sound queue (`SoundBuffer`) and player (`SoundPlayer`) that the guest's sound output
feeds, and the "ATC Sound Fix" byte filter (`ATCFrameCounts`) for DSP-bound ATC sound data.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading every source and test file of the package (MacXT HEAD
4e2299e). `ATCFrameCounts` is a compatibility filter, not hardware: the real board passes DMA
bytes to the DSP unchanged. Its frame layout comes from NeXT SoundKit's ATC decoder
(`atd_dsp/atd_spec.asm`, `process_spectrum`) as cited in the source. Policy choices are marked
**[compat]**.

Notation: multi-byte fields are big-endian. A "frame" of audio = one left + one right Int16
sample (interleaved, left first).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `EmulatorAudio` and test target `EmulatorAudioTests` of `Packages/MacXTHost/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/EmulatorAudio/SoundBuffer.swift` | 107 | `SoundBuffer` (one lock around the rest) and its `Tally`; `PlaybackRule`: lead-in and gaps. |
| `Sources/EmulatorAudio/SampleRing.swift` | 91 | `SampleRing`: the waiting samples, and their conversion. |
| `Sources/EmulatorAudio/SoundPlayer.swift` | 127 | `SoundPlayer`: the Mac's audio engine, on a queue of its own. |
| `Sources/EmulatorAudio/ATCFrameCounts.swift` | 116 | `ATCFrameCounts`: streaming filter that replaces zero ATC frame counts with $FF. |
| `Tests/EmulatorAudioTests/ATCFrameCountsTests.swift` | 97 | Swift Testing (includes one opt-in benchmark); see Part 4. |
| `Tests/EmulatorAudioTests/SoundPlayerTests.swift` | 130 | The player with a scripted engine: slow, failing, stopping by itself; two threads at one buffer. |
| `Tests/EmulatorAudioTests/SoundBufferTests.swift` | 219 | Swift Testing (includes two opt-in benchmarks); see Part 4. |

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public final class SoundBuffer: @unchecked Sendable`

| Member | Behaviour |
|---|---|
| `init()` | Empty, not playing, not muted. |
| `static let rate = 44_100` | Frames per second. |
| `var isMuted: Bool` | Locked get/set; muted output renders silence but still consumes. |
| `var pendingFrames: Int` | Samples queued / 2 (integer). |
| `struct Tally` (`rendered`, `missing`, `dropped`, each 0 by default in its `init`; Equatable, Sendable), `var tally: Tally` | Frames counted since `init`; 3.2.1. |
| `static let longestGap = 11_025` | Frames (a quarter second); 3.2.1. |
| `func append(_ samples: [Int16])` | 3.1. |
| `func take(frames: Int) -> [Int16]` | 3.1. |
| `func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int)` | 3.2. |

Every member takes one internal lock: the emulation thread appends, the audio thread renders.

### 2.2 `@MainActor public final class SoundPlayer`

| Member | Behaviour |
|---|---|
| `let buffer: SoundBuffer` | |
| `private(set) var failure: String?` | Set if the format can't be made or the engine fails to start. |
| `init(buffer:)` | 3.3. |
| `var isRunning: Bool` | Engine running. |
| `func service(now: TimeInterval = system uptime)` | 3.3. Call about once per display refresh. |
| `func stop()` | Stop the engine; discard everything queued (take(frames: Int.max / 4)). |

### 2.3 `public struct ATCFrameCounts`

| Member | Behaviour |
|---|---|
| `init(enabled: Bool = true)` | State "header", all counters 0. |
| `var enabled: Bool` | |
| `mutating func restart()` | Back to the initial state, keeping `enabled` (the DSP was started or reset). |
| `mutating func pass(_ byte: UInt8, sixteenBitWords: Bool) -> UInt8` | 3.4. |

---

## Part 3 — Detailed behaviour

### 3.1 SoundBuffer queue

Ring of capacity C = 88,200 samples (1 s of stereo), plus head index and sample count.
Constants: lead L = 4,410 samples (50 ms).

**append(samples)**: kept := min(n, C) — only the LAST C samples of an oversized append are
kept. discard := max(0, count + kept − C) oldest samples (head advances, count drops). Write
the kept samples after the tail, wrapping. count += kept. Mark "appended since last render".
(No check that n is even; callers append whole frames.)

**take(frames)**: s := min(2 × frames, count); return the s oldest samples (wrapping), remove
them. Does not touch the playing state.

### 3.2 render(left, right, frames)

1. If not playing and (count ≥ L, or count > 0 and nothing was appended since the prior
   render): playing := true. (A short sound plays once the guest stops adding.)
2. Clear "appended since render".
3. available := playing ? min(frames, count / 2) : 0. audible := muted ? 0 : available.
4. For frames 0 ..< audible, from the head (wrapping): stereo (right given): left[i] = L /
   32768, right[i] = R / 32768. Mono (right nil): left[i] = (L / 32768 + R / 32768) / 2.
   Arithmetic in Float. Because an append need not hold whole frames, a frame's two samples
   may lie on either side of the ring's end; it is still one frame.
5. Frames audible ..< frames of both channels := 0.
6. Remove 2 × available samples (muted frames are consumed too).
7. If available < frames: playing := false (underrun → wait for the lead again).

#### 3.2.1 Tally

- `dropped` += (samples discarded by an append: the oldest queued ones plus the unkept start
  of an oversized append) / 2.
- `rendered` += available at each render (muted frames count: they were taken).
- `missing`: silence inside a sound. When a render that was playing runs dry (step 7), the
  frames it could not fill start a gap. Each later render that plays nothing adds its frames
  to the gap; a gap that grows past `longestGap` is forgotten (the sound had ended). When
  playing starts again (step 1) while a gap is open, `missing` += the gap and the gap closes.

### 3.3 SoundPlayer

- init: make a standard Float, 2-channel format at 44,100 Hz (failure → `failure` = "Could not
  create the stereo audio format.", nothing attached). Attach a source node whose render
  callback calls `buffer.render` with the first audio buffer as left and the second (if any)
  as right (no first buffer → do nothing), connected to the main mixer.
- service(now): if pendingFrames > 0: clear the quiet timer; if the engine isn't running and
  there is no failure, start it (error → failure := its description). Else if running: start
  the quiet timer if unset; if it has run more than 3 s, pause the engine and clear the timer.

### 3.4 ATCFrameCounts.pass — the ATC Sound Fix **[compat]**

Position p counts every byte passed since init/restart (incremented after each call). If
`enabled` is false or `sixteenBitWords` is false, the state becomes passive (permanently
until restart). In passive state the byte is returned unchanged.

**Header state** (byte is returned unchanged):
1. Append the byte to the header buffer.
2. When the buffer reaches 24 bytes (Sun/NeXT .snd header): magic (long 0) must be $2E736E64
   (".snd"), format (long 12) = 19 (compressed), channels (long 20) = 1, data location (long 4)
   in 24…1024, data size (long 8) ≥ 20 and < $7FFFFFFF; otherwise passive. data end :=
   location + size.
3. When the buffer has more than 24 bytes and exactly location + 20 (the 20-byte compression
   subheader at the data location: original size, method, …): the long at (buffer length − 16)
   (the method) must be 2 (ATC), else passive. Otherwise state := frames; frame start := buffer
   length (the next byte's position); clear the buffer.

**Frames state**: if p ≥ data end: passive, return the byte. offset := p − frame start;
result := byte.
- offset 0: remember count := byte; if byte = 0, result := $FF.
- offset 1 (exponent): > 16 → passive (this byte still returned as is); = 16 → frame size :=
  2 (a two-byte frame).
- offsets 22…53 (32 presence bytes): presence bits += popcount(byte); at 53: frame size := 54
  + 2 × ceil(presence bits / 4).
- If frame size is known and offset = frame size − 1 (last byte of the frame): if count ≠ 0
  and count ≠ frame size → passive; next frame start := p + 1; frame size := 0; presence bits
  := 0.
Return result. Only frame-start count bytes are ever changed, and only from 0 to $FF.

---

## Part 4 — Test files

| Test | Behaviour pinned |
|---|---|
| `atcZeroCountsReachTheDSPAsFF` | Zero counts of normal frames (5, 0, 256 presence bits) and of a [0, 16] two-byte frame become $FF at exactly their offsets. |
| `atcPresentCountsAndPaddingAreUntouched` | Correct non-zero counts and trailing zero padding past the data end are unchanged. |
| `atcShortFinalFrameStillGetsItsCount` | A truncated final frame still has its zero count changed. |
| `atcOtherStreamsAreUntouched` | Format 1 or 20, stereo, method 1, non-sound data, 8-bit transfers, disabled filter: no change. |
| `atcStopsAtTheFirstFrameThatDoesNotFit` | Exponent 17 → only the first count changes; a count disagreeing with the size → nothing after it. |
| `atcLongerHeaderIsSkipped` | Data location 40 shifts the first frame to offset 60. |
| `atcRestartBeginsANewStream` | A non-sound stream makes the filter passive; restart re-arms it. |
| `soundRenderMatchesSamplewiseReference` | 400 randomized append/render steps (overflow, mute, mono, zero-frame renders) match a sample-by-sample model of 3.1–3.2 exactly, including pendingFrames. |
| `soundBufferBulkCopiesMatchSampleQueue` | append/take match a simple queue with drop-oldest overflow (C samples), including oversized appends and empty takes. |
| `soundBufferBulkCopiesRenderAcrossWrap` | Below the lead nothing plays on the first render; the next render (no new append) plays across the ring wrap: left [0.5, 0.25, 0.125, 0], right negated. |
| `soundRenderJoinsAFrameSplitAtTheRingsEnd` | With the head three samples before the ring's end (an odd take), the frame whose halves straddle the end renders correctly in stereo and mono. |
| `soundTallyCountsFramesTheMacDidNotTake` | `dropped` counts overflowed frames, including the lost start of an oversized append; `take` changes no count. |
| `soundTallyCountsSilenceInsideASoundButNotAfterIt` | `rendered` counts taken frames (muted too); silence between two stretches of sound is `missing` up to exactly `longestGap`; longer silence, and silence after the last sound, is not. |
| `soundRenderBenchmark`, `soundBufferBulkCopyBenchmark`, `atcFilterBenchmark` | Opt-in (`MACXT_SOUND_RENDER_BENCHMARK=1`, `MACXT_SOUND_BENCHMARK=1`, `MACXT_ATC_BENCHMARK=1`) timing runs with checksums; see 3.5. |

### 3.5 Performance requirements (observable through the benchmarks)

- append, take and render move samples as at most two contiguous block copies (the ring's
  two runs), never through a per-sample index with a modulo; the ring index wraps by one
  compare-and-subtract. Dividing by 32768 may be done as multiplying by 1/32768: it is a
  power of two, so the results are bit-identical.
- `pass` keeps each stage's state in fields that change in place; a frame byte must not
  rebuild an enum payload.
- Measured on the reference Mac (release build, same checksums before and after):
  `soundRenderBenchmark` stereo 27.4 → 2.3 ms, mono 27.1 → 2.4 ms, muted 17.2 → 1.7 ms;
  `soundBufferBulkCopyBenchmark` batches 54.2 → 2.4 ms, overflow 13.6 → 0.39 ms;
  `atcFilterBenchmark` ATC stream 52.2 → 33.0 ms, passive 15.0 ms unchanged.

## Part 5 — Not modelled
Sample-rate conversion (the guest's rates are produced at 44.1 kHz by NeXTKMS), host output
device selection, latency compensation, sound input, ATC decoding itself (done by the DSP).

## Part 6 — What the guest records

Added 23 December 2026.

`SoundSource` is asked by the emulation thread and never makes it wait: `begin()` and `end()` as the
guest records, `take(count)` for the next bytes, silence ($FF) where there are none. `Codec`: 8-bit
mu-law (ITU-T G.711) at 8012.8210513 a second; its encoder takes sound of any rate and channels, a
piece at a time, and lets nothing above half the rate through.

- `RecordedSound`: a sound file, played once from the first time the guest records (`--sound-input`).
- `Microphone`: the Mac's present input. It is open only while the guest records and the user allows
  it (`allow`), and is opened and closed on a queue of its own. macOS asks the user the first time;
  MacXT without its application bundle cannot let it ask, and records silence unless it was
  allowed already. `failure` says why there is silence. An answer that comes when the recording is
  over opens nothing. When the Mac's input changes it is opened again.
- The Mac hands sound over in lumps, a tenth of a second assumed. `LumpySound` begins to flow when as
  much waits as the largest lump had and 20 ms more; each time it runs dry it wants half as much
  again, up to 100 ms; when more than twice that waits, the oldest is dropped down to it. In a
  simulation of ten minutes with lumps up to 15 ms early or late and clocks half a thousandth apart,
  less than a thousandth of the samples was silence.

While the guest records, the app keeps the machine to the Mac's time, as while it plays.
