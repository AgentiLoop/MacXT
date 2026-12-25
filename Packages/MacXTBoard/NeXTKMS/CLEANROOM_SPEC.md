# NeXTKMS — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTKMS` of `Packages/MacXTBoard`: the registers at `$0200E000` through
which a NeXT board talks to its monitor — the keyboard and mouse plugged into it and its sound
box (the converter for sound out, the speaker's switches and the attenuator).

No manual for the interface is held. This document replaces the specification that was taken
from the earlier code. Its rules come from NeXT's own software and documents, and each rule
says which:

- **[kernel]** NeXT's kernel, `/sdmach` on the NeXTSTEP 3.3 disk. The file carries its symbol
  table, so the routines are read under NeXT's own names: `mon_reset`, `mon_send`,
  `mon_csr_and`, `mon_csr_or`, `km_send`, `km_reset`, `evinit`, `evintr`, `kmtrygetc`,
  `reconpoll`, `nmi`, `process_kbd_event`, `process_mouse_event`, `AlphaLockFeedback`,
  `snd_dev_intr`, `snd_device_set_volume`, `snd_device_get_parms`, `snd_device_set_parms`.
- **[driver]** NeXT's sound driver, `/usr/lib/kern_loader/Audio/audio_reloc` on the same disk.
- **[ROM]** the ROMs' keyboard routines (Rev 3.3 v74 `$01009FDE`–`$0100A56A`; Rev 2.5 v66 the
  same code at `$010089DC`) and the sound out test of Rev 2.5 v66 (`$01003E44`–`$010041F0`,
  with `$01002594`).
- **[NeXT doc]** NeXT's documentation on the NeXTSTEP 3.3 Developer disc: the reserved
  Command-key combinations (user interface guidelines), "Generating Interrupts from the
  Keyboard" (*Writing Loadable Kernel Servers*), `SNDSetVolume()`, `SNDSetMute()`,
  `SNDSetFilter()` (sound functions), `sound/soundstruct.h`, the Driver Kit's sound device;
  and `struct nvram_info`.
- **[NetBSD]** NetBSD's next68k keyboard driver, `dev/nextkbd.c` (BSD licence).
- **[measured]** what the ROMs and the systems were seen to do: Part 4.
- **[MacXT]** MacXT's own choice where the hardware leaves one open.

A rule none of them settles is **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant; `$` marks hexadecimal; times are microseconds.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTKMS/KMS.swift` | The value type `KMS`: the registers, the interrupts, what each command does. |
| `Sources/NeXTKMS/MonitorCommand.swift` | `MonitorCommand`: the commands of 3.2, and the refusal of any other. |
| `Sources/NeXTKMS/MonitorWord.swift` | `MonitorWord`: the words of 3.3 and 3.4 and the two key combinations; `PollList`. |
| `Sources/NeXTKMS/Converter.swift` | The protocol `SoundOutputDMA`; `Converter`: the time and the frames of 3.5. |
| `Sources/NeXTKMS/SoundBox.swift` | `SoundBox`: the pins, the attenuator and the filter of 3.6. |
| `Sources/NeXTKMS/CodecClock.swift` | The protocol `SoundInputDMA`; `CodecClock`: the time of 3.7. |
| `Tests/NeXTKMSTests/KMSTests.swift` | Part 5. |
| `Tests/NeXTKMSTests/KMSPartsTests.swift`, `SoundInTests.swift` | The parts by themselves, and sound in: Part 5. |
| `Tests/NeXTKMSTests/KMSMutedTests.swift`, `KMSSoundBenchmarkTests.swift` | What reaches the host for every setting of the switches; an opt-in benchmark. |

It depends on `EmulatorAudio` for the buffer the host plays from and the source it records from.

## Part 2 — Public interface

```
public protocol SoundOutputDMA {
    mutating func soundOut(atMost most: Int, ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
    func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8]   // by default, that range of ram
}
public protocol SoundInputDMA {
    mutating func soundIn(_ bytes: [UInt8], ram: inout [UInt8], interrupts: inout UInt32) -> Int     // how many there was room for
}
public struct KMS {
    public enum Unsupported: Error, CustomStringConvertible { case command(UInt8, UInt32), dataByte(UInt32), keyboardInitiatedCPUReset }
    public static let keyMouseIRQ: UInt32 = 0x0000_0008
    public static let overrunIRQ: UInt32 = 0x0000_0100
    public static let nmiIRQ: UInt32 = 0x8000_0000
    public static func register(_ address: UInt32) -> UInt32?
    public var revision: UInt8
    public var soundOutActive: Bool { get }
    public var source: (any SoundSource)?
    public var soundInActive: Bool { get }
    public var soundInQuietMicroseconds: Int { get }
    public mutating func passSoundIn(quietMicroseconds count: Int)
    public mutating func soundInMicrosecond<DMA: SoundInputDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32)
    public var sink: SoundBuffer?
    public init()
    public var recordPending: Bool { get }
    public private(set) var keyboardWordsReadByGuest: Int
    public private(set) var mouseWordsReadByGuest: Int
    public var soundOutQuietMicroseconds: Int { get }
    public mutating func reset()
    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws
    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws
    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32)
    public mutating func passSoundOut(quietMicroseconds count: Int)
    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32)
}
```

- `soundOut` gives the next bytes of the sound out DMA channel as a range of `ram`, empty when
  the channel has none.
- `interrupts` is the board's interrupt status word; the three bits are those NeXT's
  `m68k/intr.h` gives keyboard/mouse, sound overrun and NMI.
- `readByte` and `writeByte` take the offset's low four bits; the machine passes the addresses
  `register(_:)` answers for. `writeData` is a long written at offset 4.
- `modifiers`: bit 0 Control, 1 left Shift, 2 right Shift, 3 left Command, 4 right Command,
  5 left Alternate, 6 right Alternate [NetBSD `KD_CNTL` … `KD_RALT`].

## Part 3 — Behaviour

### 3.1 Registers

Twelve bytes at `$0200E000`, once [kernel: `trap` takes `$0200E000`–`$0200E00B` for the
monitor's registers; measured: nothing else is touched]. `register` answers the offset for
those addresses and nil for any other.

| Offset | Read | Write |
|---|---|---|
| 0 sound | bit 7 sound out enabled; bit 5 sound out underrun; bit 3 sound in enabled; bit 1 sound in overrun | bits 7 and 3 are kept; a 1 in bit 5 or bit 1 clears it [driver: `orib #$80`, `mon_csr_or($20)`, `mon_csr_or(8)`, `mon_csr_or(2)`; ROM `$010040EE`, `$01002594`] |
| 1 keyboard and mouse | bit 7 interrupt; bit 6 a word has arrived [NetBSD `CSR_INT`, `CSR_DATA`; kernel `km_send`, `kmtrygetc`]; bit 5 a word was lost; bit 4 NMI | a 1 in bit 5 or bit 4 clears it [kernel `evintr`: `orib #32`; `nmi`: `orib #16`; ROM `$0100A03C`, `$01009FEA`] |
| 2 line | bit 1 the line is on; bit 0 it is looped back; bits 6–4 read 0 | bits 1 and 0 are kept [kernel `mon_reset` writes the long `$00000200`; ROM `orib #2` before its first command; kernel `km_reset` sets bit 0] |
| 3 command | 0 | the command of the next data long [kernel `mon_send`] |
| 4–7 data | 0 | a long: sent with the command, 3.2. A byte write is refused (`Unsupported.dataByte`): every guest writes the long |
| 8–11 word received | the word; reading any of its bytes clears bits 7 and 6 of byte 1 and the keyboard/mouse interrupt [kernel `evintr` reads the long and acknowledges in no other way] | ignored |

Bits 6 to 4 of byte 2 are the line's clock and two busy flags, which `mon_send` and the ROM
wait out before they write a command; the line here is never busy [MacXT].

The overrun interrupt is set with the underrun bit and released when bits 5 and 1 of byte 0
are both clear. The NMI is set with bit 4 of byte 1 and released when it is cleared.

`reset()` (the machine's reset) clears the registers, the word received, the list of 3.3 and
stops sound out. The sound box keeps its settings.

### 3.2 Commands

A long written to offset 4 while bit 1 of byte 2 is set goes to the monitor with the command
byte; with the bit clear it is dropped [assumed; the ROM and the kernel set the bit first].

| Command | Data | Effect |
|---|---|---|
| `$C6` | a list of addresses | 3.3; with the line looped back the long arrives as a word instead, 3.4 |
| `$C5` | a word for one device | `$EF000000`: the address for the keyboard. Top byte `$00`: the keyboard's lights in bits 17 and 16 [kernel `AlphaLockFeedback`: `$00030000` and 0]. Both are answered with the word `$50000000`, "nothing answered" (3.4). `$F0000000`: the monitor's revision is asked; the answer is `revision` in bits 23–16 [kernel: at startup, on a board that is not `dma_chip` 313, `km_send($C5, $F0000000)` and `mon_rev` := the byte] |
| `$C4` | the output pins in bits 31–24 | 3.6 |
| `$C2` | an attenuator byte in bits 31–24 | 3.6 |
| `$C7` | one frame of sound | played if sound out is on [ROM `$01004142` and driver `$36C2`: sent to prime a converter that reports an underrun before its DMA channel has moved] |
| `$07` + flags | — | sound out, 3.5: bit 3 on, bit 4 each frame twice, bit 5 a zero frame for the second [driver: 7 with its mode byte shifted left by 3; bit 0 on, bit 1 for 22 kHz, bit 2 zero fill] |
| `$03` + flags | — | sound in, 3.7: with bit 3 on, without it off [driver: `$0B` and `$03`]; the other flags change nothing |
| `$00` | — | nothing [kernel `km_reset` sends it after its word; the long `mon_reset` writes sets it] |

Any other command, and any other word with `$C5`, is refused with `Unsupported.command`: no
guest was seen to send one, and none is answered by guessing.

### 3.3 The devices

The keyboard answers at address 0 and the mouse at address 1 [kernel `evinit`: the address
`$EF000000`, then the list `$01FFFFF1`; `evintr`: a word from an odd address is the mouse's;
ROM `$0100A374`: address 1 is passed over]. The list of command `$C6` holds an address in each
of its upper seven nibbles, `$F` for none; the last nibble is not an address [measured: the ROM
sends `$01FFFFF6`, the kernel `$01FFFFF1`]. A device's words arrive only while the line is on
and its address is in the list. The list a reset leaves is a word of zeros, which asks for the
keyboard and not the mouse.

- A key: `$10000000` (the keyboard's words [NetBSD: `mon_data >> 28` is 1]) + `$8000` (valid) +
  the modifier keys held in bits 14–8 + `$80` if the key went up + the key's code in bits 6–0
  [NetBSD `KD_VALID`, `KD_DIRECTION`, `KD_KEYMASK`; kernel `process_kbd_event`]. The Power key
  (`$58`) sends no word: it has a line of its own.
- The mouse: `$01000000` + in the low byte the left button in bit 0, set while it is up, and
  seven bits of movement above it; in the next byte the same for the right button and the
  other axis. The movement is the negative of `dx` and of `dy`, each held to −63…64 [kernel
  `process_mouse_event`: buttons at bit 0 of each byte, the seven bits sign-extended and
  subtracted from `mouseDelX` and `mouseDelY`].

### 3.4 A word arrives

From a device, as the answer to a `$C5` word, or looped back from `$C6`:

1. If it is a key going down (`$1xxxxxxx`, valid, not up) the interface itself looks at it:
   - key `$25` with left Command and left Alternate both held: `Unsupported.keyboardInitiatedCPUReset`
     [NeXT doc: "Command-Alternate-*, produced by pressing the Command and Alternate keys at the
     lower left of the keyboard in conjunction with the * key on the numeric keypad, performs a
     reset"; kernel `km_reset` loops the line back and sends `$C6` with `$1000A825` to reset the
     machine]. MacXT refuses the reset by name instead of performing it.
   - key `$26` with the right Command key held: bit 4 of byte 1 and the NMI [NeXT doc:
     "Command-Command-~ generates an NMI on systems that have two Command keys. Command-~,
     produced with just the right Command key …, displays a panel that gives the user the option
     of restarting"; kernel `nmi` reads the word at offset 8, clears bit 4, and takes both
     Command keys for the mini-monitor and the right one alone for the panel]. With the left
     Command key alone the key is a key like any other.
2. If bit 6 of byte 1 is still set, bit 5 is set: the word before was lost.
3. The word is latched, bits 7 and 6 are set, and the keyboard/mouse interrupt.

`$50000000` is "nothing answered": bit 30 makes the ROM and `evintr` pass the word over as an
event; with bit 28 clear they take it for a keyboard plugged in again and send `$EF000000`
anew, so the answer to a word that brings nothing back has both [ROM `$0100A34C`; kernel
`evintr` `$0407D512`]. That the monitor answers the address and the lights this way is
**[assumed]**: `km_send` only waits for a word, and without one it gives up after its count
[measured, 4.3].

### 3.5 Sound out

The converter plays frames of two 16-bit samples, left first, most significant byte first, at
44100 frames a second [NeXT doc, `sound/soundstruct.h`: "Sampling rates directly supported in
hardware": `SND_RATE_LOW` 22050, `SND_RATE_HIGH` 44100]. It runs from a
command `$07` with bit 3 until one without, and is driven a microsecond at a time
(`soundOutMicrosecond`; `passSoundOut` takes a stretch at once):

- When the frames it has are played (1 µs after the start) and the line is on, it asks
  `soundOut` for the next 256 bytes, 64 frames, or what is left of the buffer [MacXT2].
- None: bit 5 of byte 0 is set and the overrun interrupt; it asks again after
  `ceil(1 000 000 / 44100)` = 23 µs [MacXT policy, F1 follow-up]. This chooses the smallest
  whole-microsecond wait spanning one output-frame period, rather than an unexplained fixed
  delay. The output rate is documented above; polling at that rate is a new emulator choice,
  not a claim about the hardware's underrun timing. The same wait is used while the line is
  disabled, without requesting DMA or setting underrun. Doubled/zero-filled modes retain the
  44.1 kHz output-frame retry period. Retry waits do not consume the buffer-duration remainder.
  The former 100 µs policy is superseded; this does not establish its historical origin.
- Some: they are played (3.6), and the next are asked for when they have lasted: frames ×
  1 000 000 ÷ 44100 µs, twice that with bit 4 of the command, the remainder carried.

With bit 4 each frame is played twice; with bit 5 as well the second is a zero frame.
`soundOutQuietMicroseconds` is the time to the next request, at least 1.

Bit 7 of byte 0 is kept and read back (the ROM waits for it) but the converter does not look
at it [MacXT].

### 3.6 The sound box

The output pins (command `$C4`): pin 4 turns the speaker off, pin 3 switches the low-pass
filter in [kernel `snd_device_get_parms`: speaker on is pin 4 clear, the filter pin 3; they are
kept in NVRAM as `ni_spkren` and `ni_lowpass`; NeXT doc: "Command-volume down turns the speaker
off and on", `SNDSetMute()`, `SNDSetFilter()`]. Pins 2, 1 and 0 are the clock, data and load
lines of an old monitor's attenuator: a data bit is taken as the clock rises, and as load rises
the last eight bits taken are the attenuator's byte, if at least eight came [kernel, the volume
routine at `$0408EA18`: eleven bits, most significant first, each written with pin 1 and then
again with pin 2; then pin 0 high and low; ROM `$01003E9A` the same].

An attenuator byte — from the pins, or with command `$C2` from a kernel that found the
monitor's revision not 0 — has bit 7 for the right channel, bit 6 for the left and a count in
its low six bits [kernel: `$C0` + count when both are equal, else `$80` + the right count and
`$40` + the left; for the pins `$7C0`, `$780`, `$740` + count; ROM `$0100409A`: `$40` then
`$80`]. The count is 43 less the level, and the levels are `SNDSetVolume()`'s "integer between
1 and 43" [kernel `snd_device_set_volume`: 43 − level].

F5 manufacturer follow-up: NeXT *Spec,Asic,Monitor*, document 1162.00,
sheet 11, defines bits 1:0 as 0/2/4/6 dB and bits 5:2 as 8 dB increments
through coarse code 9; coarse code 10 specifies infinite attenuation. Thus raw
counts 0...39 have 2 dB spacing, and 40...43 are muted. Bits 6/7 select left/right.
Sheet 14, section 6.0, connects the software-driven serial pins and the newer
volume-byte command to the attenuator. Both page images were directly inspected.
Source: `https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Monitor_ASIC/ASIC-2.pdf`.
MacXT represents infinite attenuation by zero samples and extends silence to
unspecified counts 44...63 as policy, not a hardware claim. Commit `c1328ba`
changes counts 40...42 from finite gain to silence; `b6e07da` updates regressions.
This supersedes the former endpoint interpolation, not the historical audit.

NeXT's *Sound, Music, and Signal Processing: Reference* (December 1990),
printed p. 3-66 (PDF page 413), separately documents API levels 0...43.
The API endpoint alone did not establish the hardware transfer curve.
Source: `https://www.bitsavers.org/pdf/next/Release_1_Dec90/Sound_Music_and_Signal_Processing_Reference_Dec90.pdf`;
its fingerprint and research limits remain in the handoff's cycle-4 record.
These are specification/model checks, not physical attenuator measurements.

The low-pass filter undoes the emphasis of sounds recorded with it ("automatically turned on
while sounds whose format is `SND_FORMAT_EMPHASIZED` … are being played" [NeXT doc]): the
50 µs and 15 µs time constants of emphasised digital audio at 44.1 kHz, as one pole and one
zero: y = a·x + b·x′ + c·y′ with p = 2·44100·50 µs, z = 2·44100·15 µs, a = (1 + z)/(1 + p),
b = (1 − z)/(1 + p), c = (p − 1)/(1 + p); x′ and y′ are the channel's last input and output,
cleared when sound out starts from rest [the time constants **assumed** to be the standard's].
Every term of its response to an impulse is positive and they add up to 1, so its output never
leaves the range of its input. It runs with the speaker off, and stands still while switched out.

What goes to `sink`, for each sample: filtered if the filter is in, times the channel's gain,
rounded and held to 16 bits; zero while the speaker is off.

### 3.7 Sound in

Added 23 December 2026; until then command `$0B` was refused, which stopped the machine as soon as
a guest recorded. The codec gives 8012.8210513 bytes a second of 8-bit mu-law [NeXT header
`sound/soundstruct.h`: `SND_RATE_CODEC`, `SND_FORMAT_MULAW_8`]. From `$0B` until `$03`, a block of
16 is handed to the sound in channel each time it is full, every 1996.8 us, the remainder carried
[a quad longword, the channel's unit; when within it the bytes move is MacXT's]. Bytes the channel
has no room for are lost: bit 1 of byte 0 and the overrun interrupt. `source` is told of the
beginning and the end, also by `reset()`, and asked for the bytes; without one they are $FF, silence.

What the driver does [traced, NEXTSTEP 3.3, `sndrecord`]: channel control $00140000, two chained
buffers of 128 bytes, control $00070000; bit 3 of byte 0 set, bit 1 cleared; command `$0B`. At each
interrupt it chains a buffer of 256. To stop it chains no more; when the last buffer is full it clears
bit 3 and waits for the overrun, which it clears, and sends `$03`. So the overrun has to come with
bit 3 clear, too.

Checked with a source of known bytes: `sndrecord` files on NEXTSTEP 3.3 (NeXTcube, NeXTstation Turbo
Color), on OPENSTEP 4.2 and while `sndplay` played hold those bytes, none lost, from the 129th on:
the file's header is 128 bytes long, as much as the first buffer.

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every read and write of the registers with its value, every
command with its data, every word handed to the guest, every buffer taken from the sound out
channel. Runs, on the NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation Turbo Color:
the ROM at its monitor with keys typed and the mouse moved; the ROM's power-on test with "sound
out tests" on; NeXTSTEP 3.3 and OPENSTEP 4.2 to the Workspace, then mouse movement, both
buttons, keys, Command-keys that make the system beep, the volume and brightness keys,
Command-volume (speaker and filter), Command-Shift (the lights); and the three ~ combinations.
Raw logs, NeXT's routines as disassembled, and the passages of NeXT's documentation:
`~/Documents/MacXT-provenance/evidence/km`.

### 4.1 What the guests do

| | Seen |
|---|---|
| registers | bytes 0–3 read and written; the long at 4 written; bytes 8–11 read. Nothing at 12–15 or beyond |
| byte 0 written | 0, `$20`, 2, `$80`, `$A0` (each the byte as read with a bit set or cleared) |
| byte 1 written | 0, `$20`, `$E0` |
| byte 2 written | 2 only (the reset key combination apart) |
| commands | `$C5` with `$EF000000`, `$00030000`, 0 and, on turbo boards, `$F0000000`; `$C6` with `$01FFFFF6` (ROM, before every look: 800,000 times in 48 s at the monitor) and `$01FFFFF1` (kernel, every three seconds while no sound plays); `$C4`; `$C2` (turbo); 3, 7, `$0F`, `$17`, `$1F`; 0 |
| a beep (NeXTSTEP) | `$80` then `$A0` to byte 0, command `$1F`, four buffers of 2048 bytes, underrun, byte 0 written without bit 7, command `$17` twice |
| the ROM's sound test | command 7, the attenuator set through the pins, command `$0F`, `$80` to byte 0, 8 or 23 buffers, underrun, command 7; "Sound Out" in the list of tests passed |

### 4.2 NeXT's routines

- `mon_send(command, data)` waits while bits 5 and 4 of byte 2 are both set, writes the
  command to byte 3 and the data to the long at 4. With sound out enabled (byte 0 bit 7) on a
  board that is not turbo it first waits for bit 6 of byte 2 to rise and fall. The same routine
  serves the printer's registers at `$0200F000` (`lpr_send`).
- `km_send` is `mon_send` and then a wait for bit 6 of byte 1, up to 100,000 looks.
- `evintr` reads the long at 0 and the long at 8. Bit 21 of the first (byte 1 bit 5): it writes
  the byte back with bit 5 and calls `AllKeysUp`. Otherwise the word's address is its top byte's
  low nibble: `$F` and words with bit 30 are passed over; odd is the mouse, even the keyboard.
- `nmi`: on a board that is not turbo it reads the long at 8, sets bit 4 of byte 1, and — for a
  key going down — opens the mini-monitor when both Command bits are in the word, the
  restart panel when the left one is not.
- The sound driver starts sound out with `dma_start`, bit 7 and then bit 5 of byte 0 (`orib`),
  and the command 7 with its mode; then, up to 100 times, it looks whether the channel moved;
  if byte 0 shows an underrun and the channel has not moved it sends `$C7` with 0 and
  `mon_csr_or($20)`. At an underrun interrupt: `mon_csr_and(~$80)`, the command without "on",
  `mon_csr_or($20)`.
- The ROM's sound test does the same by hand. NeXT's *System Test Error Codes* names its two
  failures: E1 "DMA sound-out start failed" (the channel never moves) and E2 "DMA transfer of
  sound-out data failed" (it has not finished 200 ms later).

### 4.3 One rule at a time

Each rule of the earlier module was taken out or changed by itself and seven runs repeated (the
monitor and the sound test on a NeXTcube and a NeXTcube Turbo, NeXTSTEP on a NeXTcube and a
NeXTstation Turbo Color, OPENSTEP on a NeXTcube Turbo). "Same" is the same picture pixel for
pixel and the same count of words, buffers, underruns and commands.

| Changed | Outcome |
|---|---|
| byte 3 reads 0 instead of 7 after a buffer and `$0F` after an underrun | same |
| bit 6 of byte 0 not set after a buffer | same |
| a 1 in bit 5 of byte 0 clears the underrun while sound out is on as well | same |
| a 1 in bit 5 of byte 1 clears bit 5 alone, not bits 7 and 6 with it | same |
| clearing bit 1 of byte 2 does not reset the interface | same (no guest clears it) |
| twelve registers once, instead of sixteen repeated through `$0200Exxx`; bytes 12–15 not kept | same |
| the answer `$50000000` instead of `$70000000` | same |
| the answer `$40000000` | the ROM sends `$EF000000` 400,000 times at its monitor; the systems crawl |
| no answer to `$EF000000` and the lights | same pictures; each `km_send` runs out its 100,000 looks |
| the revision's answer without `$20000101` around it | same |
| revision 1 on the boards that are not turbo | same: their kernel does not ask |
| revision 0 on a turbo board | the kernel sets the volume through the pins instead of `$C2`; same pictures |
| words delivered whatever the list says | same (both devices are always listed) |
| loopback not acted on | same (no run resets by the keyboard) |

### 4.4 The ~ key

With the earlier module the key `$26` with either Command key raised the NMI without latching
the word; the kernel's `nmi` then read whatever word had come last. Measured with NeXTSTEP 3.3
on a NeXTcube: all three combinations (both Command keys, the right one, the left one) opened
the "Restart or power off?" panel. With this module, as NeXT's documentation has it: both keys
open the NMI mini-monitor (`nmi>`), the right key alone the panel, the left key alone neither.

### 4.5 The earlier model and this one

Gone: the status byte at offset 3 and bit 6 of byte 0; the stored data long and the four bytes
at 12–15; the repeats of the block; the reset of the interface when its enable bit is cleared
and by command `$FF`; the keyboard's settable address and the stored last word of each device;
the read of a device's word by `$C5` (`$1x`) and the version of the mouse; the `$20000101`
around the revision; the underrun by command `$0F` and the refusals in loopback; the rule that
an underrun cannot be cleared while sound out is on; the clearing of the underrun by the stop
command; the write of 2 to byte 1; the limit of `$C2` to a newer monitor. Changed: the NMI
(4.4); the reset keys need both keys at the lower left held, whatever else is; the answer
"nothing answered" is `$50000000`; commands and `$C5` words no guest sends are refused.

Compared with the earlier module, final code, 16 runs with the scripts of this part (the
monitor and the sound test on the four boards, NeXTSTEP and OPENSTEP on the four boards): the
same picture pixel for pixel and the same counts in every one.

### 4.6 Assumed

- The answer to the address and to the lights (3.4).
- That a command is dropped while the line is off (3.2).
- 2 dB for each of the attenuator's steps, and the filter's time constants (3.6).
- The value of the revision a turbo board's monitor gives: 1 (`BoardFacts.kmsRevision`); the
  kernel only asks whether it is 0.

## Part 5 — Tests

`KMSTests.swift` drives the interface as NeXT's software does: the twelve registers; nothing
sent while the line is off; `evinit`'s three commands and a key as `process_kbd_event` takes
it; mouse words decoded as `process_mouse_event` decodes them; the list and the overrun as the
ROM clears it; the ~ and * combinations; `km_reset`'s loopback; the revision; what no guest
sends; sound out started, run dry and stopped as the driver does it; the time between
requests; the attenuator set as the kernel sets it through the pins and by `$C2`, measured in
decibels at the host; the speaker's switch; the filter's step and high-frequency response.

`KMSPartsTests.swift`: the filter at full scale against the recurrence of 3.6; sound left alone
at full volume; the frames of the three modes; no drift over a second of buffers; the poll list;
which of the 256 command bytes are taken.

Machine-level tests of the registers on the bus, the interrupts and the DMA channel are in the
root `Tests/MacXTTests/KMSTests.swift` and `TurboBoardTests.swift`.

`SoundInTests.swift`: the codec's rate over ten seconds, by microseconds and by leaps; the driver's
way to stop; silence without a source.

## Part 6 — Not modelled

- The line's timing: its busy flags and clock in byte 2.
- Bit 3 of byte 0 beyond being kept: the codec runs by its commands alone.
- The keyboard's lights. Its Power key is the clock chip's (MacXTMachine `CLEANROOM_SPEC.md`, 3.8.2).
- The reset by Command-Alternate-*: refused, not performed.
- An ADB keyboard and mouse on a turbo board (the ROM's flag at `mg@(997)` and the kernel's
  `adb_` routines): the boards here have the monitor's keyboard.
- A monitor's own interrupts and the kernel's handling of a bus error at these registers.
