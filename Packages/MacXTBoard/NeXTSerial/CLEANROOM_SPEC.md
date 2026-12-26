# NeXTSerial — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTBoard/NeXTSerial/` (library product `NeXTSerial`):
the NeXT board's glue around its Zilog Z8530 serial controller: where the chip's four ports
sit in the register space, the clock-select byte beside them, and the bit of the board's
interrupt status that follows the chip's request line.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: `SCC.swift` as it stood in MacXTCore (MacXT HEAD 0e5636b), its tests, its
callers in `BoardRegisters.swift` and `BoardRegisterIO.swift` (same commit), and the
application's `CLEANROOM_SPEC.md` (3.6; that text is now in MacXTMachine's
`CLEANROOM_SPEC.md`, same number).
Manuals: the chip is the `Z8530` module of MacXTChips, written from the Zilog Z8530 SCC
Serial Communications Controller Technical Manual and specified in its own
`CLEANROOM_SPEC.md`; this module adds nothing to the chip. The controller's address and its
interrupt bit are NetBSD `sys/arch/next68k/include/cpu.h` (`NEXT_P_SCC`, `NEXT_I_SCC`), as is the
clock-select byte (`NEXT_P_SCC_CLK`); the order of the ports is its `dev/zs.c`'s (channel A one byte
above channel B, data two above control). NeXT's own software agrees (3.1). Only the moments at which
the interrupt bit is refreshed are in no source; they are marked **[compat]**.

Notation: `$` = hexadecimal. Channel A is the chip's channel 0, channel B its channel 1.
`interrupts` is the board's 32-bit interrupt-status word, passed in by the consumer.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTSerial` and test target `NeXTSerialTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `Z8530` (package `MacXTChips`). |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the code came from. |
| `PROVENANCE.json` | 12 | The files it was taken from and their SHA-256. |
| `Sources/NeXTSerial/SerialPorts.swift` | 88 | The `SerialPorts` value type. |
| `Tests/NeXTSerialTests/SerialRoutingTests.swift` | 125 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

`public struct SerialPorts` (in MacXTCore it was called `SCC`, the same name as the chip's
type; it was renamed when it moved so that the two can be told apart)

| Member | Behaviour |
|---|---|
| `public typealias Unsupported = Z8530.SCC.Unsupported` | The chip's error for a DMA request mode it does not model. |
| `public static let interrupt: UInt32 = 0x0002_0000` | The serial controller's bit in the board's interrupt status. |
| `public static func contains(_ address: UInt32) -> Bool` | 3.1. Usable from inlined code in other modules. |
| `public init()` | A chip as it comes out of a hardware reset; clock-select byte 0. |
| `public var transmitRequest: Bool` | The chip's: channel A asks for transmit bytes by DMA. Usable from inlined code. |
| `public mutating func readByte(at address: UInt32, interrupts: inout UInt32) -> UInt8` | 3.2. |
| `public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws` | 3.3. |
| `public mutating func transmitRequested(_ value: UInt8, interrupts: inout UInt32)` | 3.4. |
| `public mutating func reset(interrupts: inout UInt32)` | 3.5. |

---

## Part 3 — Detailed behaviour

### 3.1 Address decode
`contains(address)`: the address is one of the five bytes $02018000–$02018004. NeXT's ROMs (Rev 2.5 v66
`$01003214`–`$01003352`, Rev 3.3 v74 `$010048C0`–`$010049FE`) and kernel (`zsintsetup`, `zsputc`) use these
and no others [read, and measured on the four boards with NEXTSTEP 3.3 and OPENSTEP 4.2]; they write the
clock byte with one byte, $30 on a turbo board and $0A on the others. (Until 26 December 2026 eight bytes
answered every 512 through 8 KiB. Nothing used that, no source had it, and Previous has it on the boards
that are not turbo.)

By offset:

| Offset | Port |
|---|---|
| 0 | channel B control |
| 1 | channel A control |
| 2 | channel B data |
| 3 | channel A data |
| 4 | the clock-select byte |

`readByte` and `writeByte` assume `contains` was true; for any other offset they act on the
clock-select byte.

### 3.2 readByte
- Clock-select: returns the byte. `interrupts` is not touched.
- Control: the chip's control read of that channel. Data: the chip's data read of that
  channel. Then the interrupt bit is refreshed (3.6).

### 3.3 writeByte
- Clock-select: stores the byte. `interrupts` is not touched.
- Control: the chip's control write of that channel, which can throw `Unsupported`; the
  interrupt bit is refreshed whether it throws or not.
- Data: the byte is sent on that channel (the chip's `send`); the interrupt bit is
  refreshed.

### 3.4 transmitRequested(value, interrupts)
A byte that the board's DMA moved from memory to the transmitter of channel A: handed to
the chip's `transmitRequested`, then the interrupt bit is refreshed.

### 3.5 reset(interrupts)
The chip's hardware reset (registers the reset does not define keep their values);
clock-select := 0; the interrupt bit is refreshed.

### 3.6 The interrupt bit **[compat]**
Refreshing sets bit $00020000 of `interrupts` if the chip's interrupt request is asserted and
clears it otherwise. No other bit is changed. The bit is therefore the chip's request line as
of the last port access, DMA byte or reset; an access to the clock-select byte does not
refresh it.

### 3.7 How the machine uses it (MacXT `BoardRegisters`, `BoardRegisterIO`)
Byte accesses to addresses for which `contains` holds go to `readByte` / `writeByte` with the
board's interrupt status; `Unsupported` stops the machine. While `transmitRequest` holds and
the DMA controller's SCC channel is ready to transmit, device time is kept to single
microseconds and each microsecond one byte is taken from that channel and handed to
`transmitRequested`. The board's reset calls `reset`.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `serialWritesMirrorPendingInterrupts` | Through channel B's and channel A's control address: the bit follows master interrupt enable, a pending transmit interrupt and its reset, and a write of WR8; other interrupt bits untouched; `reset` clears it. |
| `serialFailedWritesStillMirrorInterrupts` | A control write that throws `Unsupported` still refreshes the bit from the chip, whichever way the board's copy was wrong. |
| `serialClockAccessDoesNotMirrorInterrupts` | Offset 4 stores and reads one byte and leaves a stale interrupt bit alone; the next control read corrects it. |
| `serialPortsAnswerInFiveBytes` | `contains` for the five bytes, and for others around and above them. |
| `serialTransmitRequestFollowsTheChipAndDMABytesMirrorTheInterrupt` | `transmitRequest` after WR1 = $C0 on channel A; a DMA byte in local loopback raises the bit and reading the data port clears it; `reset` ends the request. |
| `serialControlRoutingBenchmark` | Opt-in (`MACXT_SCC_ROUTING_BENCHMARK=1`): a million pairs of control writes, checksum of the interrupt word. |

Through the machine's bus the same is pinned by the application's `SCCTests` and
`CubeBoardTests`.

## Part 5 — Not modelled
What the clock-select byte selects, baud rates, the serial lines themselves (only the chip's
local loopback moves data), and DMA into memory from the receiver.
