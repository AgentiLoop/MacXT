# NeXTKMS — Clean Room II specification

| | |
|---|---|
| Module | `NeXTKMS` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTKMS/Sources/NeXTKMS/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the hardware facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the file is organised, and what things are called inside it are yours to choose.
   Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.

## 2. What the device is

NeXT machines connect keyboard, mouse and the speaker/headphone sound path through the
display ("monitor") cable. On the CPU board, a serial interface chip at $0200E000 talks over
that cable: the CPU writes a command byte and a 32-bit data word to send something to the
monitor side (sound samples, volume settings, keyboard and mouse polling), and the monitor
side sends back 32-bit records (key presses, mouse motion, answers to queries). Sound output
is 16-bit stereo at 44.1 kHz, fetched from memory by a DMA channel; the interface asks for the
next buffer when it is due and complains (underrun) if none is there. The monitor-side sound
path has a serial volume chip with per-channel attenuation, mute, and a de-emphasis switch.

In the emulator, the host owns all timing. It calls the sound entry points once per
emulated microsecond (or tells the chip how many quiet microseconds went by), hands in key and
mouse events, and supplies a `SoundBuffer` (from `EmulatorAudio`) that collects the output.

## 3. Public interface (fixed)

```swift
import EmulatorAudio
import Foundation

public protocol SoundOutputDMA {
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
}

public struct KMS {
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8, UInt32)
        case keyboardReset
        public var description: String { get }
    }

    public static let keyMouseInterrupt: UInt32 = 0x0000_0008
    public static let monitorInterrupt: UInt32 = 0x0000_0010
    public static let soundOverrunInterrupt: UInt32 = 0x0000_0100
    public static let nmiInterrupt: UInt32 = 0x8000_0000

    public var revision: UInt8 = 0
    public private(set) var soundOutActive = false
    public var sink: SoundBuffer?

    public init()

    public var recordPending: Bool { get }
    public var soundOutQuietMicroseconds: Int { get }

    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws
    public mutating func reset()
    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws
    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32)
    public mutating func passSoundOut(quietMicroseconds count: Int)
    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32)
}
```

Error descriptions, exactly (hex is upper case, zero padded to 2 and 8 digits):
- `command(op, data)` → `Unimplemented KMS command $0B (data $12345678)`
- `keyboardReset` → `Unimplemented keyboard-initiated CPU reset`

`interrupts` is the host's interrupt-status word. The chip only sets or clears its four bits
above; all other bits come back unchanged.

`SoundOutputDMA.soundOut` returns the RAM index range of the next sound buffer, empty when the
channel has nothing to give. Of `SoundBuffer` this module uses only `append(_:)` (interleaved
left/right `Int16` samples) and `SoundBuffer.rate` (44 100).

## 4. Programming model

### 4.1 Register window

The chip decodes only the low four bits of the offset it is given (the host passes whole bus
addresses). Multi-byte registers are big-endian: byte 0 of a word is bits 31–24.

| Offset | Read | Write |
|---|---|---|
| 0 | sound control (SCSR) | see 4.3 |
| 1 | keyboard/mouse control (KMCSR) | see 4.3 |
| 2 | transmit control (TCSR) | see 4.3 |
| 3 | command status | command byte (not readable) |
| 4–7 | byte n of the last data word written | the byte, copied into all four bytes of a data word, then handled as `writeData` (may throw) |
| 8–11 | byte n of the last received record; **also acknowledges** (4.6) | ignored |
| 12–15 | byte n of a scratch word | replaces byte n of the scratch word |

A 32-bit write to offset 4 (the host routes those to `writeData`) is the normal way to send
data. All registers start at 0.

### 4.2 Control bits

TCSR keeps only its two low bits: $02 = enabled (out of reset), $01 = loopback (commands are
interpreted as if they came from the monitor side; used by the ROM self test).

SCSR bits the chip itself sets or clears:

| Bit | Meaning |
|---|---|
| $80, $08 | software-owned; replaced by every write of offset 0 |
| $40 | sound-out request: the chip has asked DMA for a buffer |
| $20 | sound-out underrun |
| $04, $02 | sound-in status (only ever cleared) |

KMCSR bits:

| Bit | Meaning |
|---|---|
| $80 | record available |
| $40 | record not yet read (`recordPending` is exactly this bit) |
| $20 | overrun: a record arrived while the previous one was unread |
| $10 | NMI acknowledge field (only cleared) |
| $0E | monitor-interrupt field (only cleared) |

### 4.3 Writes to the control registers

**Offset 0 (SCSR).** Bits $80 and $08 take the written value. Then:
- if the value has $20 and sound out is *not* running: clear SCSR $60 and the sound overrun
  interrupt (while sound out runs, this request is ignored);
- if the value has $02: clear SCSR $06 and the sound overrun interrupt.

**Offset 1 (KMCSR).** Value bit $20 clears KMCSR $E0 and the key/mouse interrupt; bit $10
clears KMCSR $10 and the NMI interrupt; bit $02 clears KMCSR $0E and the monitor interrupt.
Nothing is stored directly.

**Offset 2 (TCSR).** If the chip is enabled and the new value lacks $02, the chip is reset
(4.9) first. Then TCSR becomes value AND 3.

**Offset 3** stores the command byte for the next data write.

### 4.4 Data writes

`writeData(v)` always stores v as the data word. If the chip is not enabled nothing else
happens. Otherwise the stored command byte is acted on, using the loopback table when TCSR $01
is set and the normal table otherwise. The command byte is not consumed: every data write
repeats it.

**Normal commands** (first matching row wins; "top" is bits 31–24 of the data):

| Command | Condition | Action |
|---|---|---|
| $FF | data = $FFFFFFFF | reset the chip (4.9) |
| $C6 | | poll mask := data |
| $C5 | | keyboard/mouse query (4.7) |
| $C7 | | if sound out runs: play the data as one frame (bytes 0–1 left, 2–3 right) |
| $C4 | | serial volume access with top (4.10) |
| $C2 | `revision` > 0 | direct volume word with top (4.10) |
| (c AND $C7) = $07, c has $08 | | sound-out start (4.8) |
| (c AND $C7) = $07, c lacks $08 | | sound-out stop: running := false, SCSR $60 cleared |
| (c AND $C7) = $03, c has $08 | | throw `command(c, data)` (sound input is not modelled) |
| (c AND $C7) = $03, c lacks $08 | | clear SCSR $06 |
| anything else | | nothing (including $FF with other data, and $C2 on revision 0) |

**Loopback commands:**

| Command | Action |
|---|---|
| $C6 | the data word arrives as a record (4.6; may throw) |
| $0F | underrun: command status := $0F, SCSR |= $20, set the sound overrun interrupt |
| $C7 or $07 | throw `command(c, data)` |
| others | nothing |

### 4.5 Records and devices

The chip keeps 16 device slots (32-bit, all 0 at reset), a device address (only bits $0E
matter) and a poll mask. A device number d is **polled** when any of the six nibbles of the
poll mask at bit positions 31–28, 27–24, 23–20, 19–16, 15–12, 11–8 equals d. (With a poll mask
of 0, device 0 is polled and device 1 is not.)

**`key(keycode, modifiers, down)`**
- keycode exactly $58 (the power key): ignored completely.
- Otherwise, with k = device address AND $0E, slot k becomes
  $8000 + (modifiers AND $7F) × $100 + ($80 when `down` is false) + (keycode AND $7F).
  Modifier bits: $01 control, $02 left shift, $04 right shift, $08 left Command, $10 right
  Command, $20 left Alternate, $40 right Alternate.
- If enabled and k is polled, the record slot | (($10 | k) << 24) arrives (4.6). Errors from
  arrival propagate.

**`mouse(dx, dy, left, right)`**
- Each delta is clamped to −63…63, negated, and kept as 7 bits (two's complement): m(δ) =
  (−clamp(δ)) AND $7F.
- With k = (device address AND $0E) | 1, slot k becomes
  m(dy) << 9 | ($100 if `right` is false) | m(dx) << 1 | (1 if `left` is false).
  (Buttons are active-low: a pressed button gives 0.)
- If enabled and k is polled, slot | (k << 24) arrives. Any error from arrival is swallowed.

### 4.6 Arrival and acknowledge

When a record r arrives:
1. Two key presses are intercepted before they become records. They are recognised only when
   bits 30–28 of r are 001 (keyboard), bit 15 is set (valid) and bit 7 is clear (press);
   bits 14–8 are the modifiers and bits 6–0 the key.
   - key $26 (backquote) with modifiers non-zero and containing no bit other than $08/$10
     (one or both Command keys): set the NMI interrupt; no record, nothing else changes.
   - key $25 (keypad `*`) with modifiers exactly $28 (left Command + left Alternate): throw
     `keyboardReset`. **[compat]** (the restart is not modelled).
2. Otherwise r becomes the record word; if KMCSR $40 was already set, KMCSR gains $20
   (overrun); KMCSR gains $C0; the key/mouse interrupt is set.

Reading any of offsets 8–11 clears KMCSR $C0 and the key/mouse interrupt (overrun $20 stays
until software clears it via offset 1). Each of the four byte reads acknowledges.

### 4.7 Keyboard/mouse query (command $C5)

Let q = data bits 31–24, a = bits 23–16, n = q AND $0F.

| q | Effect |
|---|---|
| $0F | device address := 0, poll mask := 0, all slots := 0; then the no-response record |
| $EF | device address := a AND $0E on revision 0, or 0 on any later revision; then the no-response record |
| q has $10 and q < $20 (user poll) | slot n | $2000_0000 arrives; then the no-response record |
| q has $10 and q ≥ $E0 (version) | ($0102 if n is odd, else $0101) | (`revision` << 16) | $2000_0000 arrives; **no** further record |
| anything else | the no-response record only |

The no-response record is $7000_0000 arriving through 4.6. **[compat]** Because it follows the
user-poll answer, a user poll ends with the record word $7000_0000 and KMCSR $E0 (overrun set).

### 4.8 Sound output

State: running flag, a mode (command bits $30), a microsecond countdown, a remainder (a
fraction of a microsecond in units of 1/44100), and two de-emphasis filters.

**Start** (command with (c AND $C7) = $07 and $08): if not already running, both filters are
returned to rest (zero history). Running := true; mode := c AND $30; countdown := 1;
remainder := 0. A start while running keeps the filters but resets the timing and mode.

Mode bits: $10 = each frame is output twice (22.05 kHz source); $20 = the second copy is
silence instead of a repeat (only meaningful with $10).

`soundOutQuietMicroseconds` = max(1, countdown), whether or not sound runs.

`passSoundOut(quietMicroseconds: n)`: if running, countdown −= n (may go negative).

`soundOutMicrosecond`:
1. not running → nothing;
2. countdown −= 1; if it is still above 0 → nothing more;
3. countdown := 100;
4. not enabled → nothing more (loopback does not stop it);
5. command status := $07, SCSR |= $40;
6. ask `dma.soundOut` once;
7. empty range → underrun (command status := $0F, SCSR |= $20, set sound overrun
   interrupt); countdown stays 100;
8. otherwise f = (range length ÷ 4, rounded down) × (2 if mode $10 else 1);
   remainder += f × 1 000 000; countdown := remainder ÷ 44 100 (integer); remainder := the
   rest; then play `ram[range]`.

### 4.9 Reset

The chip resets when TCSR loses $02 while enabled, on command $FF with all-ones data, and on
`reset()`. Afterwards: all four control bytes 0, command 0, data word 0, record word 0, sound
not running, device address 0, poll mask 0, all slots 0. The internal reset also clears the
key/mouse, sound overrun, monitor and NMI interrupt bits. `reset()` does the same but leaves
the caller's interrupt word alone (it has no access to it).
**[compat]** Kept across every reset: scratch word, `revision`, `sink`, sound mode, countdown
and remainder, both filters, and the whole volume state.

### 4.10 Volume

State: muted, de-emphasis, a gain per channel (left, right; 1.0 at power-on, kept across
resets), an 11-bit shift register with a bit count, and the previous serial control byte.

**Serial access** (command $C4, value t = top byte):
- muted := t has $10; de-emphasis := t has $08 (immediately, every access);
- if t has $01 (strobe): try to latch;
- else if the previous byte had $01 (strobe released): shift register and count := 0;
- else if t has $04 and the previous byte did not (rising clock): shift the bit
  (t AND $02 ≠ 0) in at the bottom; count += 1;
- remember t as the previous byte.

**Direct word** (command $C2, revision > 0, value t): load $700 | t with count 11, try to latch,
then clear shift register and count. Mute, de-emphasis and the previous serial byte are not
touched.

**Latch** succeeds only if the count is exactly 11 and the top three of the eleven bits are
111. Then level = min(low 6 bits, 43); bit 6 selects left, bit 7 right (either or both, or
neither). Each selected channel gets gain 1 for level 0, 0 for level 43, otherwise
10^(−level/10). Failed latches change nothing.

### 4.11 Turning bytes into samples

Played bytes are taken four at a time; a trailing group of fewer than four is ignored. Each
group is a frame: left = signed big-endian 16-bit from bytes 0–1, right from bytes 2–3.

If there is no sink, nothing happens (no filter advances). Otherwise exactly one
`sink.append` is made per play, even an empty one when there is no whole frame. The appended
array holds, for each frame in order, for each copy (one, or two with mode $10), the left
then the right sample, computed as:

1. the input is the frame's sample, or 0.0 for the second copy when mode $20 is set;
2. if de-emphasis is on, the input goes through that channel's filter (below) — the filter
   sees every copy, including inserted silence;
3. if muted, the result is 0; otherwise it is the filtered value times the channel gain,
   rounded to nearest with halves away from zero, then clamped to −32768…32767.

Muting therefore keeps the output length and keeps advancing the filters while de-emphasis is
on; while de-emphasis is off the filters do not move at all.

**De-emphasis filter [compat]** (emulator choice: the standard compact-disc curve, not a
measurement of NeXT's circuit): a first-order shelf with time constants 50 µs (pole) and
15 µs (zero), discretised with the bilinear transform at 44 100 Hz. With
P = 2 · 44100 · 50e-6 and Z = 2 · 44100 · 15e-6, each output is
y = ((1+Z)·x + (1−Z)·x_prev + (P−1)·y_prev) / (1+P), in `Double`, where x_prev and y_prev are
that channel's previous input and output (0 at rest). DC gain is 1; gain at half the sample
rate is 0.3. Compute the three coefficients exactly as written ((1+Z)/(1+P), (1−Z)/(1+P),
(P−1)/(1+P)) and evaluate a·x + b·x_prev + c·y_prev in that order, so results round the same.

## 5. How MacXT uses it

`BoardRegisters` owns one `KMS`, sets `revision` to 1 on turbo boards and 0 otherwise, and
passes its interrupt-status word to every call.
- Byte accesses in $0200E000…$0200EFFF go to `readByte(at:)`/`writeByte(_:at:)` with the full
  address. A 32-bit write whose address has low nibble 4 in page $0200E goes to `writeData`.
- `NeXTMachine` feeds host keys through `key(_:modifiers:down:)` and mouse motion/buttons
  through `mouse`, but only while `recordPending` is false, so records are not lost.
- `BusTiming` calls `soundOutMicrosecond` every emulated microsecond while `soundOutActive`;
  the quiet-time planner uses `soundOutQuietMicroseconds` and reports skipped time through
  `passSoundOut`. `soundOutActive` also forces real-time pacing in `Emulator`.
- The DMA side is NeXTDMA's `DMAController` (`SoundOutputDMA`); `sink` is the session's
  `SoundBuffer`. A board reset calls `reset()`. A thrown `Unsupported` stops emulation with
  its description.

## 6. Test vectors

"enable" = write $02 to offset 2. "send(c, d)" = write c to offset 3 then `writeData(d)`.
Records are read as offsets 8–11 combined big-endian. `S` is a `SoundBuffer`; "take" is
`S.take(frames:)`. Control registers are listed as offsets 0,1,2,3.

| # | Steps | Expected |
|---|---|---|
| 1 | `interrupts` $4000_0000; enable; `key($4A, down: true)` | `interrupts` $4000_0008; controls $00,$C0,$02,$00; `recordPending` |
| 2 | after 1: `key($4B, modifiers: $02, down: false)` | controls $00,$E0,$02,$00 |
| 3 | after 2: read record | $1000_82CB; controls $00,$20,$02,$00; `interrupts` $4000_0000; not pending |
| 4 | after 3: send($C6, $1000_0000); `mouse(dx: 5, dy: −3, left: true, right: false)`; read; `mouse(dx: −100, dy: 100, left: false, right: true)`; read | $0100_07F6; $0100_827F |
| 5 | after 4: `key($4A, down: true)` | no record (device 0 not polled) |
| 6 | send($C5, $F100_0000) on revision 0, then on revision 1; send($C5, $F000_0000) | records $2000_0102, $2001_0102, $2001_0101 |
| 7 | revision 0: send($C5, $1000_0000); read controls, record | KMCSR $E0; record $7000_0000 |
| 8 | send($C5, $EF07_0000); send($C6, $6000_0000); `key($10, down: true)`; read | $1600_8010 |
| 9 | fresh; TCSR ← $03; send($0F, 0) | controls $20,$00,$03,$0F; `interrupts` $0000_0100 |
| 10 | after 9: send($C6, $1234_5678); read | $1234_5678 |
| 11 | after 10: send($07, $DEADBEEF) | throws, description `Unimplemented KMS command $07 (data $DEADBEEF)` |
| 12 | TCSR ← $02; send($0B, $1234_5678) | throws `Unimplemented KMS command $0B (data $12345678)` |
| 13 | `key($25, modifiers: $28, down: true)` (device 0 polled) | throws `Unimplemented keyboard-initiated CPU reset` |
| 14 | command ← 0; write $AB to offset 5; read 4…7 | $AB,$AB,$AB,$AB |
| 15 | write $11→13, $22→15, $33→9; read 12…15 | $00,$11,$00,$22 |
| 16 | after 15 (enabled), `interrupts` $FFFF_FFFF; TCSR ← $00 | `interrupts` $7FFF_FEE7; controls all 0; scratch still $00,$11,$00,$22 |
| 17 | fresh with sink; enable; send($0F, 0) | running; quiet 1 |
| 18 | after 17: `soundOutMicrosecond` with RAM [$40,$00,$C0,$00], DMA returning all RAM | 1 request; quiet 22; controls $40,$00,$02,$07; take → [16384, −16384] |
| 19 | after 18: `passSoundOut(21)`; microsecond with 2048 bytes | 2 requests; quiet 11610; 512 frames pending |
| 20 | after 19: 10 microseconds | still 2 requests; quiet 11600 |
| 21 | fresh, enable, send($0F,0); microsecond with DMA returning empty | 1 request; controls $60,$00,$02,$0F; `interrupts` $100; quiet 100 |
| 22 | after 21: write $20 to offset 0; then write $88 | first: unchanged ($60, overrun still set, because sound runs); then SCSR $E8 |
| 23 | after 22, `interrupts` = $100: `reset()` | `interrupts` still $100; not running; controls all 0; quiet still 100 |
| 24 | after 18-style start: send($07, 0) | not running; SCSR $00 (bits $60 cleared) |
| 25 | mode $10: send($1F,0), send($C7,$4000_C000), take; then one microsecond with 4 bytes | [16384,−16384,16384,−16384]; quiet 45 |
| 26 | mode $30: same | [16384,−16384,0,0]; quiet 45 |
| 27 | revision 0, running: send($C2,$4700_0000), send($C7,$4000_4000) | [16384, 16384] (ignored) |
| 28 | revision 1: send($C2,$4700_0000), send($C7,$4000_4000); then send($C2,$AB00_0000), same frame | [3269, 16384]; then [3269, 0] |
| 29 | then send($C2,$C000_0000), send($C7,$7FFF_8000) | [32767, −32768] |
| 30 | then send($C4,$1000_0000), send($C7,$7FFF_8000) | [0, 0] |
| 31 | then send($C4,$0800_0000), send($C7,$4000_4000) twice | [7035, 7035], then [10491, 10491] |
| 32 | then send($C4,0); clock in the 11-bit word $785 MSB first (for each bit b: send($C4, (b·2)<<24), send($C4, (b·2+4)<<24)); send($C4,$0100_0000); send($C7,$4000_4000) | [16384, 5181] |
| 33 | then send($07,0); send($C7,$4000_4000) | nothing appended |
| 34 | poll mask 0, `interrupts` 0: `key($26, modifiers: $10, down: true)` | `interrupts` $8000_0000; no record |
| 35 | `key($58, down: true)` | nothing |
| 36 | write $10 to offset 1 | NMI bit cleared (`interrupts` 0) |
| 37 | package test `kmsSoundSamplesAreStable` | checksums [187782, 474090, −323268, 71586, 45030, 35563, 27198, 751296, −845739, 106265, 260885, −174345, −518475, −233988, −365637, −115929, 2908, −146178] |
| 38 | TCSR $03 while sound runs; microsecond with 4 bytes | DMA still asked (loopback does not block requests) |

## 7. Not modelled

Sound input and its DMA (throws), the keyboard-initiated restart (throws), the power key,
keyboard LEDs and other monitor-side device writes, monitor interrupts (only their clear is
modelled), real serial timing of keyboard and mouse records, analog accuracy of volume and
filter.
