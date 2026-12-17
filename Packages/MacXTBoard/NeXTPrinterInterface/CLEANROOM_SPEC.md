# NeXTPrinterInterface — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTBoard/NeXTPrinterInterface/` (library product
`NeXTPrinterInterface`), the NeXT Laser Printer interface registers at $0200F000, modelled
with no printer connected (registers and transmitter loopback only).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NeXTPrinterInterface/Printer.swift` (MacXT
HEAD 5defc07) and the package's test file. NetBSD `next68k/include/cpu.h` documents the
interface address ($0200F000, NEXT_P_PRINTER), its DMA CSR ($02000090) and its interrupt
bit; no NeXT manual for the register behaviour is held. Policy choices are marked
**[compat]**.

Notation: bit 0 is least significant.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTPrinterInterface` and test target `NeXTPrinterInterfaceTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy-extraction notice (not clean-room). |
| `EXTRACTION.json`, `PROVENANCE.json` | 12 each | Identical; source/extracted SHA-256 hashes. |
| `Sources/NeXTPrinterInterface/Printer.swift` | 112 | The `Printer` value type: address decode, four CSR bytes, data register, loopback command handling, interrupt computation, reset. |
| `Tests/NeXTPrinterInterfaceTests/PrinterTests.swift` | 39 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct Printer` | One interface. |
| `public enum Printer.Unsupported: Error, CustomStringConvertible` | Single case `dataRequest`; description "Unimplemented printer DMA data request". |
| `public static let interrupt: UInt32 = 0x0000_0800` | Board interrupt-status bit. |
| `public static func register(_ address: UInt32) -> UInt32?` | 3.2. |
| `public init()` | All registers 0. |
| `public mutating func readByte(_ register: UInt32, interrupts: inout UInt32) -> UInt8` | 3.3. `register` must be 0–7. |
| `public mutating func writeByte(_ value: UInt8, register: UInt32, interrupts: inout UInt32) throws` | 3.4. |
| `public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws` | 3.5 — the aligned long write to $0200F004. |
| `public mutating func reset(interrupts: inout UInt32)` | 3.6. |

---

## Part 3 — Detailed behaviour (Printer.swift)

### 3.1 State and bits

Byte registers: DMA CSR (offset 0), printer CSR (1), transmit CSR (2), command status (3,
read), command (3, write — separate storage, not readable). A 32-bit data register (offsets
4–7, big-endian). All zero initially.

| Register | Bit | Name |
|---|---|---|
| DMA CSR | $40 | DMA out request |
| DMA CSR | $20 | DMA out underrun |
| DMA CSR | $04 | DMA in request |
| DMA CSR | $02 | DMA in overrun |
| printer CSR | $08 | interrupt |
| printer CSR | $04 | data available |
| printer CSR | $02 | data overrun |
| transmit CSR | $02 | transmit enable |
| transmit CSR | $01 | loopback |

### 3.2 Address decode

`register(address)`: if address ∈ [$0200F000, $02010000) and (address AND $F) < 8, return
address AND $F; else nil. The eight registers repeat every 16 bytes.

### 3.3 readByte(register, interrupts)

- 0: DMA CSR. 1: printer CSR. 2: transmit CSR. 3: command status. No side effects.
- 4–7: clear "data available" in the printer CSR, re-evaluate the interrupt (3.7), and return
  byte (register − 4) of the data register, big-endian (4 = bits 31..24 … 7 = bits 7..0).

### 3.4 writeByte(value, register, interrupts)

- 0 (DMA CSR): bits 7 and 3 ($88) are replaced from `value`; other bits keep their state.
  If value has $20, clear $20 and $40. If value has $02, clear $02 and $04. Re-evaluate the
  interrupt (3.7).
- 1 (printer CSR): store `value` whole (the on/off bit is stored; no printer powers up). If
  value has $02, clear $02 and $04. Re-evaluate the interrupt (3.7).
- 2 (transmit CSR): remember whether transmit enable was set; store bits 1..0 of value
  (other bits stay 0). If it was enabled and the new value lacks enable, perform `reset`
  (3.6). **[compat]** Disabling the transmitter resets the whole interface.
- 3: command := value (does not change the readable command status).
- 4–7: call writeData with the byte replicated to all four lanes (value × $01010101). May
  throw.

### 3.5 writeData(value, interrupts)

1. If the transmit CSR lacks loopback or lacks enable: ignore (the command goes to the
   absent printer). Return normally.
2. Dispatch on the stored command:
   - $C4 (general-purpose input) or $E7 (copyright message): command status := command;
     data := value; if "data available" is already set, set "data overrun", else set "data
     available"; set interrupt (3.7, set form).
   - $07 (data request): throw `Unsupported.dataRequest` with no state change. (A looped
     data request would start printer DMA, which is not modelled.)
   - $0F (data out underrun): command status := command; set DMA CSR $20; set interrupt.
   - anything else: no effect.

### 3.6 reset(interrupts)

All byte registers, the command and the data register := 0; clear `interrupt` in
`interrupts`.

### 3.7 Interrupt helpers

- Set form: printer CSR |= $08; `interrupts` |= `interrupt`.
- Re-evaluate: if printer CSR has $04 or $02, or DMA CSR has $20 or $02: set form. Otherwise
  clear printer CSR $08 and clear `interrupt`.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `printerDecodesEightRegistersEverySixteenBytes` | Offsets 0 and 7 decode, 8 does not, aliasing at $0200FFF3, nil at $02010000. |
| `printerLoopbackReceivesCommandData` | Command $C4 ignored with transmitter off; with enable+loopback it raises the interrupt, printer CSR reads $0C, command status $C4, data byte $12; reading the data acknowledges (printer CSR 0, line clear). |
| `printerDataRequestIsUnsupportedAndDisableResets` | Command $07 throws; $0F sets underrun ($20); turning enable off resets DMA and transmit CSRs and clears the line. |

## Part 5 — Not modelled
The printer itself (power, page data), printer DMA, scanner data in, any receive path other than loopback.
