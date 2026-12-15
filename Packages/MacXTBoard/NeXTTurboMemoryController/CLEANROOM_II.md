# NeXTTurboMemoryController — Clean Room II specification

| | |
|---|---|
| Module | `NeXTTurboMemoryController` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTTurboMemoryController/Sources/NeXTTurboMemoryController/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document. Do not open the module's current sources, its git history
   or Clean Room I.
2. Only section 3 is fixed word for word. Storage, helpers, file layout and internal names
   are yours to choose; do not try to reconstruct the earlier layout.
3. Section 6 is the acceptance test, together with the package tests, a differential run
   against the checkpoint build and the five headless boots.
4. **[compat]** marks emulator policy rather than documented hardware. Reproduce it.

## 2. What the device is

Turbo NeXT boards (NeXTcube Turbo, NeXTstation Turbo and Turbo Color) replace the older
memory/video glue with one controller chip, the TMC. Its register page at $0220xxxx tells
the ROM what kind of board it is on, holds memory configuration, an NMI latch, and the video
timing generator with its vertical-retrace interrupt. NeXTSTEP 3.3 and OPENSTEP 4.2 read
the screen size of a turbo machine from the display counts in the timing registers, which
is how MacXT offers screen sizes other than 1120 × 832.

## 3. Public interface (fixed)

```swift
public struct TMC {
    public static let videoInterrupt: UInt32      // == 0x0000_2000
    public static let nmiInterrupt: UInt32        // == 0x8000_0000
    public let systemControl1: UInt32
    public var displaySize: (width: Int, height: Int)?
    public init(station: Bool, color: Bool)
    public static func register(_ address: UInt32) -> UInt32?
    public func readByte(_ offset: UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, offset: UInt32, interrupts: inout UInt32)
    public mutating func videoRetrace(interrupts: inout UInt32)
    public mutating func reset()
}
```

`interrupts` is the board's interrupt-status word. Only `videoInterrupt` and `nmiInterrupt`
are ever changed in it.

## 4. Programming model

### 4.1 The page

`register(address)` accepts addresses whose top 16 bits are $0220 and returns the low 16
bits as the offset. It rejects (nil) everything else, and also the page $02208000–$022080FF,
which belongs to the turbo ADB controller (a separate module).

### 4.2 Register map

Multi-byte registers are big-endian: the lowest offset holds the most significant byte.

| Offsets | Register | Width | Power-on / reset value | Writable |
|---|---|---|---|---|
| 0–3 | system control 1 (board identity) | 32 | `systemControl1` | no |
| 16–19 | memory control | 32 | $0D17038F | yes, see 4.4 |
| 35 | NMI latch | 8 (bit 0 only) | 0 | yes |
| 128 | video control | 8 | 0 | yes, see 4.4 |
| 136–139 | horizontal timing | 32 | $31048118 | yes |
| 140–143 | vertical timing | 32 | $10430340 | yes |
| every other offset | — | — | reads 0 | writes ignored |

The timing words are laid out as: front porch in bits 31–25, sync width in bits 24–19, back
porch in bits 18–12, display count in bits 11–0. The reset values decode to: horizontal
porch $18, sync $20, back porch $48, display $118 (1120 pixels counted in fours); vertical
porch 8, sync 8, back porch $30, display $340 (832 lines).

### 4.3 Board identity

`systemControl1` is fixed at construction:

| `station` | `color` | value | meaning |
|---|---|---|---|
| false | any | $0FFF8FDF | NeXTcube Turbo |
| true | false | $FFFF4FDF | NeXTstation Turbo (monochrome) |
| true | true | $FFFF5FDF | NeXTstation Turbo Color |

(In each value the CPU-type nibble at bits 15–12 is 8, 4 or 5; a station also sets the four
slot bits 31–28; unused bits are 1.) **[compat]** MacXT Turbo processors now run at **50 MHz**,
not 33 MHz. The identity words above remain unchanged for ROM compatibility; they do not
set the processor's execution frequency. Keep the 100 ns memory encoding and the existing
register test vectors unchanged.

### 4.4 Writes

- Memory control: each byte is replaced by the value written, except that bit 2 of offset 18
  never sticks (the board has no parity memory). Writing $FF to offset 18 reads back $FB.
- NMI latch (35): keeps bit 0 of the value. When the kept bit is 1, `nmiInterrupt` is set in
  `interrupts`; when 0, it is cleared.
- Video control (128): stores the value with bit 0 forced to 0. Bit 0 in the written value is
  the acknowledge: if it is 1, `videoInterrupt` is cleared in `interrupts`. Bit 1 is the
  retrace-interrupt enable; bit 2 (display enable) is stored but has no effect.
  **[compat]** Writing with bit 0 clear still drops the stored pending bit, but leaves the
  interrupt line as it was.
- Timing registers: each byte replaced by the value written.
- Identity and unlisted offsets: ignored.

### 4.5 Reads

Reads never change state. Every listed register returns its byte. With `displaySize` set,
the two timing registers read back with their 12-bit display field replaced by
width ÷ 4 (integer division) for horizontal, height for vertical. The replacement is OR-ed
in after clearing only bits 11–0, so a value larger than $FFF spills into higher bits.
**[compat]** The stored timing words are not changed by the override, so whatever the guest
writes, the override is what it reads back while it is set.

### 4.6 Retrace

`videoRetrace` is called by the host at the start of each vertical retrace. If bit 1 of video
control is set, it sets bit 0 (pending) of video control and sets `videoInterrupt`.
Otherwise it does nothing.

### 4.7 Reset

`reset()` restores every writable register to its value in 4.2. `systemControl1` and
`displaySize` keep their values. It has no `interrupts` parameter and touches no interrupt
line.

## 5. How MacXT uses it

Turbo boards route `register(_:)` hits to this controller (after the ADB page is excluded),
call `videoRetrace` from the display's frame timing, set `displaySize` from the user's
screen-size choice, and call `reset()` on a board reset.

## 6. Test vectors

`interrupts` starts at $1234_4321 unless stated; bits other than $2000 and $8000_0000 must
stay as they were.

| # | Steps | Expected |
|---|---|---|
| 1 | `TMC(station:false,color:false).systemControl1`; `(true,false)`; `(true,true)` | $0FFF8FDF; $FFFF4FDF; $FFFF5FDF |
| 2 | `register` of $02200010, $0220FFFF | $10, $FFFF |
| 3 | `register` of $02208000, $022080FF, $02210000, $021FFFFF | nil each |
| 4 | fresh station colour: bytes 0–3 | $FF $FF $5F $DF |
| 5 | fresh: bytes 16–19; 136–139; 140–143 | $0D $17 $03 $8F; $31 $04 $81 $18; $10 $43 $03 $40 |
| 6 | horizontal display count (bytes 138–139 & $FFF); vertical (142–143) | 280; 832 |
| 7 | `displaySize = (1920, 1080)`; read counts | 480; 1080 |
| 8 | after 7, write $00 to 139 and 143; read counts | still 480; 1080 |
| 9 | after 8, `reset()`; read counts | 480; 1080 (override kept) |
| 10 | write $FF to offset 18; read 18 | $FB |
| 11 | write $03 to 35 | reads 1; interrupts has $8000_0000 |
| 12 | write $02 to 35 | reads 0; $8000_0000 cleared |
| 13 | fresh, interrupts 0: `videoRetrace` | video control 0; interrupts 0 |
| 14 | write $02 to 128; `videoRetrace` | 128 reads 3; interrupts has $2000 |
| 15 | after 14 write $03 to 128 | 128 reads 2; $2000 cleared |
| 16 | after 14 (line set) write $02 to 128 | 128 reads 2; $2000 still set |
| 17 | read offsets 4, 20, 34, 129, 144; write $55 to each and read again | 0 each time |
| 18 | `displaySize = (20000, 9000)`; read 136–139 | $31 $04 $93 $88 (5000 = $1388 spills into bit 12) |

## 7. Not modelled

What the memory control word configures, parity, the actual video timing generator, anything
at offsets not listed in 4.2. ADB lives in `NeXTADB`.
