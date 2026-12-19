# NeXTKMS — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTKMS/` (library product `NeXTKMS`), the NeXT
keyboard/mouse/sound ("monitor", KMS) interface at $0200E000: command/data registers, the
keyboard and mouse record path, sound output timing and the volume control logic.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTKMS/KMS.swift` (MacXT HEAD 855fa71) and the
package's test file. NetBSD `next68k/include/cpu.h` documents the address (NEXT_P_MON) and
interrupt bits; no NeXT manual for the monitor chip is held, so modelled commands are those
NeXTSTEP and the ROM issue. Policy choices are marked **[compat]**.

Notation: bit 0 is least significant. Long registers are big-endian: lane n of a long is bits
(31 − 8n)…(24 − 8n).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTKMS` and test target `NeXTKMSTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `EmulatorAudio` (package `MacXTHost`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/NeXTKMS/KMS.swift` | 418 | `SoundOutputDMA` protocol and the `KMS` value type: registers, command dispatch (CPU→interface and loopback), keyboard/mouse device emulation, sound output loop, volume control, de-emphasis filter, sample conversion. Imports Foundation and EmulatorAudio. |
| `Tests/NeXTKMSTests/KMSTests.swift` | 95 | Swift Testing; see Part 4. |
| `Tests/NeXTKMSTests/KMSSoundBenchmarkTests.swift` | 71 | Swift Testing: sample checksums for every sound mode, and an opt-in benchmark; see Part 4. |

From EmulatorAudio: `SoundBuffer` (class) with `static let rate = 44_100` and
`append(_ samples: [Int16])` (interleaved stereo).

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public protocol SoundOutputDMA`
`mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>` — the next
buffer of sound-out DMA as a range of RAM indices; empty when the channel has nothing.
(NeXTDMA's `DMAController` conforms.)

### 2.2 `public struct KMS`

| Member | Behaviour |
|---|---|
| `init()` | All state zero/false; gains 1.0; revision 0; no sink. |
| `enum Unsupported: Error, CustomStringConvertible` | `command(UInt8, UInt32)` → "Unimplemented KMS command $XX (data $XXXXXXXX)" (uppercase hex, 2 and 8 digits); `keyboardReset` → "Unimplemented keyboard-initiated CPU reset". |
| `static let keyMouseInterrupt: UInt32 = 0x0000_0008` | |
| `static let monitorInterrupt: UInt32 = 0x0000_0010` | |
| `static let soundOverrunInterrupt: UInt32 = 0x0000_0100` | |
| `static let nmiInterrupt: UInt32 = 0x8000_0000` | |
| `var revision: UInt8` | 0 on non-turbo, 1 on turbo boards (set by the consumer). |
| `private(set) var soundOutActive: Bool` | |
| `var sink: SoundBuffer?` | Receives played stereo frames at 44.1 kHz. |
| `mutating func readByte(at offset: UInt32, interrupts:) -> UInt8` | 3.2. |
| `mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts:) throws` | 3.3. |
| `mutating func writeData(_ value: UInt32, interrupts:) throws` | 3.4 — aligned long write to $0200E004. |
| `mutating func reset()` | 3.5 with a discarded interrupt word. |
| `var soundOutQuietMicroseconds: Int` | max(1, sound wait counter). |
| `mutating func passSoundOut(quietMicroseconds count: Int)` | If sound out active: wait counter −= count. |
| `mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma:, ram:, interrupts:)` | 3.9. |
| `mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts:) throws` | 3.7. |
| `mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts:)` | 3.7. |
| `var recordPending: Bool` | Key/mouse CSR bit 6 set (record not yet read). |

`interrupts` is the board interrupt-status word; only the four bits above are changed.

---

## Part 3 — Detailed behaviour (KMS.swift)

### 3.1 State

Byte registers: sound CSR (offset 0), key/mouse CSR (1), transmit CSR (2), command status
(3, read). Command byte (3, write). Data long (last written data). Key/mouse data long
(received record). Scratch long ($0200E00C). Device address; poll mask (32 bits); device data
[16] longs. Sound: active flag, mode (command bits $30), wait counter, remainder. Volume:
muted, de-emphasis, gain[2] (Double, start 1.0), shift register (8-bit), bit count, the pins
as last written. Filter: input[2], output[2] (Double).

Transmit CSR bit 1 = interface enabled (out of reset); bit 0 = direction (1 = commands
"from the interface", i.e. loopback, 3.6).

### 3.2 readByte(offset AND $F)

| Off | Value |
|---|---|
| 0, 1, 2, 3 | sound CSR, key/mouse CSR, transmit CSR, command status |
| 4–7 | lane (off − 4) of the data long |
| 8–11 | lane (off − 8) of the key/mouse data; also clears key/mouse CSR bits 7–6 and the key/mouse interrupt (acknowledge) |
| 12–15 | lane (off − 12) of the scratch long |

### 3.3 writeByte(value, offset AND $F)

- 0: sound CSR bits 7 and 3 := value's bits 7 and 3. If value bit 5 and sound out is not
  active: clear CSR bits 6–5 and the overrun interrupt. If value bit 1: clear CSR bits 2–1 and
  the overrun interrupt.
- 1: value bit 5 → clear key/mouse CSR bits 7–5 and key/mouse interrupt; bit 4 → clear CSR
  bit 4 and the NMI interrupt; bit 1 → clear CSR bits 3–1 and the monitor interrupt.
- 2: if transmit bit 1 was set and value bit 1 is clear: reset (3.5). Then transmit CSR :=
  value AND 3.
- 3: command := value.
- 4–7: writeData(value × $01010101) (byte replicated to four lanes). May throw.
- 8–11: ignored.
- 12–15: the corresponding lane of the scratch long := value.

### 3.4 writeData(value)

data := value. If transmit bit 0 set: loopback dispatch (3.6); else CPU command (3.6). May
throw.

### 3.5 Reset (internal, with interrupts)

All four CSR bytes 0; sound out inactive; command 0; data 0; key/mouse data 0; device address
0; poll mask 0; device data all 0; clear the key/mouse, overrun, monitor and NMI interrupts.
Kept: scratch, revision, sink, volume/filter state, sound mode/wait. **[compat]**

### 3.6 Command dispatch

**CPU → interface** (transmit bit 0 clear). Ignored unless transmit bit 1 is set.
- $FF with data $FFFFFFFF: reset.
- $C6: poll mask := data.
- $C5: keyboard/mouse access (3.8).
- $C7: if sound out active, play one frame from the four data bytes (3.10).
- $C4: output pins := the data's top byte (3.11).
- $C2 and revision > 0: attenuator byte := the data's top byte (3.11).
- Otherwise kind := command AND $C7:
  - kind $07 (sound out): command bit 3 set → start: if not already active, zero the filter
    state; active := true; mode := command AND $30; wait := 1; remainder := 0. Bit 3 clear →
    sound CSR bits 6–5 cleared, inactive.
  - kind $03 (sound in): bit 3 set → throw `command(command, data)`; clear → sound CSR bits
    2–1 cleared.
  - anything else ignored ($C2 on revision 0 included).

**Loopback** (transmit bit 0 set). Ignored unless transmit bit 1 set.
- $C6: receive(data) (3.7; may throw).
- $0F: command status := $0F; sound CSR |= $20; set overrun interrupt.
- $C7, $07: throw `command(command, data)`.
- others ignored.

### 3.7 Records

**receive(value)** — a record arriving for the CPU:
1. A keyboard record has 1 in bits 30–28; bit 15 marks it valid, bits 14–8 are the modifier
   keys held ($08 left Command, $10 right Command, $20 left Alternate), bit 7 is set on a
   release and bits 6–0 are the key. For a valid key press from the keyboard:
   key $26 (`) with one or both Command keys and no other modifier → set the NMI interrupt
   and stop (no record); key $25 (keypad *) with exactly left Command and left Alternate →
   throw `keyboardReset`. These are NeXT's documented NMI-monitor and restart key presses;
   the address bits 27–24, bit 31 and bits 23–16 play no part.
2. key/mouse data := value; if CSR bit 6 is already set (unread), set bit 5 (overrun — the
   prior record is lost); CSR |= $C0; set the key/mouse interrupt.

Polled check: a device number d matches if any of the six nibbles of the poll mask at bit
positions 28, 24, 20, 16, 12, 8 equals d.

**key(keycode, modifiers, down)**: keycode $58 (power) → ignored entirely. d := device
address AND $0E. device data[d] := $8000 | (modifiers AND $7F) << 8 | ($80 if release) |
(keycode AND $7F). Modifier bits from 0: control, left shift, right shift, left command,
right command, left alternate, right alternate. If transmit bit 1 is set and d is polled:
receive(record | ($10 | d) << 24) (may throw).

**mouse(dx, dy, left, right)**: x := (−clamp(dx, −63…63)) AND $7F; y likewise from dy.
d := (device address AND $0E) | 1. device data[d] := y << 9 | ($100 if right button UP) |
x << 1 | (1 if left button UP). If transmit bit 1 set and d polled: receive(record | d << 24)
(errors ignored).

### 3.8 Keyboard/mouse access ($C5)

request := data bits 31–24; argument := bits 23–16; device := request AND $F.
- request $0F: device address := 0, poll mask := 0, device data all 0.
- request $EF: device address := argument AND $0E on revision 0; 0 on revision ≥ 1.
- else if request bit 4 set, by request bits 7–5:
  - 0 (user poll): receive(device data[device] | $20000000).
  - 7 (version): receive(($0102 if device odd else $0101) | revision << 16 | $20000000) and
    STOP (no further record).
  - other: nothing.
- Finally (all paths except version): receive($70000000) — the "no response" record. So a
  user poll leaves the no-response record as the latest data with overrun set. **[compat]**

### 3.9 soundOutMicrosecond(dma, ram, interrupts)

1. Not active → return.
2. wait −= 1; if wait > 0 → return.
3. wait := 100.
4. Transmit bit 1 clear → return (nothing reaches the CPU in reset).
5. command status := $07 (sound out request); sound CSR |= $40.
6. range := dma.soundOut(ram, interrupts).
7. Non-empty: frames := (range length / 4) × (2 if mode bit $10 else 1); remainder +=
   frames × 1,000,000; wait := remainder / 44,100; remainder := remainder mod 44,100; play
   RAM[range] (3.10).
8. Empty: command status := $0F (underrun); sound CSR |= $20; set the overrun interrupt.

(One 4-byte frame → wait 22 µs.)

### 3.10 play(bytes)

No sink → nothing. Each complete 4-byte group is a frame: left = signed big-endian 16-bit of
bytes 0–1, right = bytes 2–3 (trailing partial frame ignored). copies := 2 if mode bit $10
else 1; zero-fill := mode bit $20. For each copy, for channel left then right:
1. x := 0 if (copy = 2nd and zero-fill) else the channel's sample.
2. If de-emphasis: the compact-disc de-emphasis curve, H(s) = (1 + s·15 µs) / (1 + s·50 µs),
   through the bilinear transform at the output rate R (44,100): with p = 2·R·50 µs and
   z = 2·R·15 µs, y := ((1 + z)·x + (1 − z)·x_prev + (p − 1)·y_prev) / (1 + p) (per-channel
   state; x_prev := x, y_prev := y); x := y. Gain 1 at DC, 15/50 at R/2.
   **[compat]** emulator policy: the standard curve, not a measurement of NeXT's circuit.
3. x := 0 if muted, else round(x × gain[channel]) (nearest, ties away from zero).
4. Clamp to −32768…32767; append.
Then one `sink.append` with all interleaved samples of the call.

Performance: the volume, mute and de-emphasis settings and both filters' state may be read
once per call and kept in locals, and the output written into storage sized up front; each
channel's filter must still see its samples in the order above, so every sample is the same.

### 3.11 Sound attenuator, mute and de-emphasis

output pins(v) (command $C4): muted := v bit 4; de-emphasis := v bit 3. Bits 2, 1 and 0 are the
attenuator's clock, data and load; a line rises when it is 1 in v and was 0 in the byte
written before, which is then replaced by v.
- clock rises: the 8-bit shift register takes v bit 1 at its low end (its oldest bit is
  lost); count += 1.
- load rises: if count is 8 or more, attenuator byte := the shift register; count := 0.

attenuator byte(b): steps := b AND $3F; gain := 0 if steps is 43 or more, else
10^(-steps x 2 / 20). Bit 6 gives the gain to channel 0 (left), bit 7 to channel 1 (right).

#### Sound attenuator: evidence

No manual for the monitor's sound box is held. What 3.11 says was measured on MacXT itself
(December 2026) by logging every $C4 and $C2 command of NeXTSTEP 3.3 on a NeXTcube (ROM 2.5
v66) and a NeXTcube Turbo (ROM 3.3 v74) while the keyboard's volume keys were pressed:

- At start-up the non-turbo kernel writes the bytes 0 0, then 2 6 five times, then 0 4 six
  times, then 0 1 0: bit 1 is set up, bit 2 goes high and low once a bit, and bit 0 pulses once
  after eleven bits. The bits were 1 1 1 1 1 0 0 0 0 0 0.
- Each press of volume-down (key $02) sends one such word with the low six bits one higher, up
  to 101011 (43), after which more presses send nothing; volume-up (key $1A) counts down again
  to 0. The first five bits were 1 in every word.
- The turbo kernel sends the same counts with one $C2 command each: $C0, $C1, ... $EB. So the
  byte $C2 carries is the low eight bits of the serial word, and bits 7 and 6 were set in every
  one (the keys move both channels together).
- Command-volume-down writes $10 to the pins, and 0 when pressed again; Command-volume-up
  writes $08. NeXT's SoundKit (`NXSoundOut`, on the NeXTSTEP 3.3 Developer disk) names three
  switches of its sound-out device: `setAttenuationLeft:right:`, `setSpeakerMute:` and
  `setDeemphasis:`.

Not established by this, and so **[compat]** assumptions: the size of a step (2 dB), that 43
steps is silence, which of bits 6 and 7 is the left channel, and what a word of another length
or with other leading bits does (the leading three bits are not looked at; fewer than eight
bits are ignored).

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `keyboardRecordAcknowledgesOnlyItsInterrupt` | With the interface enabled and poll mask 0 (device 0 polled via zero nibbles), a key press of $4A gives record $1000804A, sets only the key/mouse bit (other interrupt bits preserved), and reading data lanes 8–11 acknowledges it. |
| `soundRequestsRespectTimingAndUnderrun` | Command $0F starts sound out; the first microsecond requests DMA; one frame waits 22 µs; after passing 21 quiet µs the next tick requests again, an empty buffer raises the overrun interrupt and waits 100 µs; after reset no more requests. |
| `commandBackquoteRaisesTheNMIAndTheRestartKeysAreRefused` | Key $26 pressed with modifiers $08, $10 or $18 raises only the NMI interrupt and leaves no record; with $0A, on release, or with no modifier it is an ordinary record; key $25 with $28 throws; with $30 it is an ordinary record. |
| `kmsSoundSamplesAreStable` | For modes 0, $10 and $30, de-emphasis off and on, and no volume word, $47 and $8C clocked in serially: three 2 KiB buffers give fixed sample checksums. |
| `kmsSoundBenchmark` | Opt-in (`MACXT_KMS_BENCHMARK=1`): 4,000 buffers each in three settings. Reference (release, harness included): 10.1 → 7.4 ms, 12.9 → 7.9 ms, 25.3 → 15.2 ms, same checksums. |
| `deemphasisIsTheCompactDiscCurve` | With de-emphasis on, a step of 16384 gives 7035 first and settles at 16384; alternating ±16384 settles at 15/50 of that level (within 1). |

## Part 5 — Not modelled
Sound input and CODEC DMA (throw), the keyboard-initiated reset (throws), the power key,
keyboard LEDs and other device register writes, real keyboard/mouse timing, analog filter
accuracy.
