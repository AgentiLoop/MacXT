# Bt463RAMDAC — Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/RAMDAC/` (library product `Bt463RAMDAC`): the
host (MPU) interface of a Brooktree Bt463 RAMDAC. Re-derived on 19 December 2026; Part 4 is the
evidence. Video output is not produced here: the consumers render from their video memory.

Sources: NetBSD's `sys/dev/ic/bt463reg.h` (BSD licence), which gives the chip's four host ports,
each internal register's address and its number of read/write cycles, the 16 window type
entries and the 528 palette entries, in Brooktree's terms; and the logged traffic of the
guests (Part 4). Brooktree's own data sheet is not held by the project.

## Part 1 — Interface

| Member | Behaviour |
|---|---|
| `Bt463()` | Address 0, cycle 0, every register and palette entry 0. |
| `readByte(_ register: UInt32) -> UInt8` | Host read of port `register & 3`. |
| `writeByte(_ value: UInt8, register: UInt32)` | Host write of port `register & 3`. |

Consumers: the colour boards map the ports at $02018100–$02018103 (non-turbo) and
$0201C000–$0201C003 (turbo); the NeXTdimension at $FF200000, one port every four bytes.

## Part 2 — Behaviour

State: a 12-bit address, the cycle position (0–2), the registers below that keep something, 528
palette entries of three bytes.

- **Port 0** (address low) and **port 1** (address high, its low four bits): write the byte of
  the address and restart the cycle position. Reads give the address bytes and change nothing.
- **Port 3** (palette): the entry at the address, byte by byte; after the third byte the
  address moves on by one (12 bits, wrapping). Entries from 528 on read 0 and keep nothing,
  but the address still moves.
- **Port 2** (registers): the register at the address. Registers of three cycles: $100 and
  $101 (cursor colours), $20E and $20F (input and output signature), $300–$30F (window type
  table). Registers of one cycle: $201–$203 (commands), $205–$20D (read and blink masks, test),
  and the read-only $200 (ID) and $220 (revision), which read 0 and keep nothing. Every other
  address has no register: reads give 0, writes are lost, the address stays. After the last
  cycle of a register the address moves on by one.
- The two ports share the cycle position. A register of one cycle reached with the position at 1 or 2,
  a colour having been left unfinished, takes its one byte and the address moves on, with the
  position back at 0 [assumed; no guest does it. The earlier code let the position run on, into
  the registers after and then out of its storage, which stopped the program].
- A window type table entry is stored byte by byte as the bytes arrive.

## Part 3 — Not modelled

The ID and revision values (nothing reads them), the signature registers' contents, the
register values' effect on the picture, a partly written window entry being held back.

## Part 4 — Evidence

Every access to the chip was logged (address, cycle, port) with the ROMs (Rev 2.5 v66, Rev 3.3
v74) at their monitor and under NeXTSTEP 3.3 and OPENSTEP 4.2, on the NeXTstation Color and
Turbo Color (1,500 M instructions each) and with a NeXTdimension in the NeXTcube and the
NeXTcube Turbo (2,000 M instructions), ten runs:

- The guests write the address, the 528 palette entries, registers $201–$203 and $205–$20D,
  the cursor colours, the window type table and registers $20E and $20F. The same writes in
  every run.
- The only read in any run is port 2 at address $20D (the test register), once, by the
  NeXTdimension's ROM.
- No guest read the ID, the revision, a window entry, a cursor colour or the palette back.

Replacing the earlier module (which returned $2A and $0A for the ID and revision and held a
window entry back until its third byte) with this one gave the same registers and the same
picture, pixel for pixel, in all ten runs. The ID and revision values and the held window entry
were Previous's (`ramdac.c`: `BT463_ID`, `BT463_REV`, `wtt_tmp`) and are gone.
