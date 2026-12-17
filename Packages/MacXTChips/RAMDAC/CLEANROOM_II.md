# Bt463RAMDAC — Clean Room II specification

| | |
|---|---|
| Module | `Bt463RAMDAC` (target in `Packages/MacXTChips/Package.swift`, sources in `RAMDAC/Sources/Bt463RAMDAC/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document and public Brooktree Bt463 documentation. Do not open the
   module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. Storage, helpers, file layout and internal names
   are yours; do not try to reconstruct the earlier layout.
3. Section 6 is the acceptance test, together with the package tests, a differential run
   against the checkpoint build and the five headless boots (color and NeXTdimension
   included).
4. **[compat]** marks emulator policy rather than documented hardware. Reproduce it.

## 2. What the device is

The Brooktree Bt463 is a 24-bit RAMDAC used on the NeXTstation Color and on the
NeXTdimension board. The host sees four byte-wide ports: two that load a 12-bit internal
address, one that reaches the control registers at that address, and one that reaches the
colour palette. Wide entries (24-bit colours, window-type entries) are moved one byte per
access — red, then green, then blue — and the address moves on by itself after the last
byte. MacXT uses the chip only so that guest software can program it and read it back; the
emulator's displays do not take their colours from it.

## 3. Public interface (fixed)

```swift
public struct Bt463 {
    public init()
    public mutating func readByte(_ register: UInt32) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: UInt32)
}
```

The port is `register & 3`; higher bits of `register` are ignored. No other public members.

## 4. Programming model

### 4.1 State

- a 12-bit address ($000–$FFF);
- a byte position within the current wide entry (0, 1 or 2);
- the control registers (section 4.3) — all 0 at `init` **[compat]** (the real chip's
  power-on contents are undefined);
- a palette of 528 entries ($000–$20F) × 3 bytes, all 0 at `init`;
- a 24-bit assembly latch for window-type entries, 0 at `init`.

### 4.2 Ports

| Port | Read | Write |
|---|---|---|
| 0 | address bits 7–0 | sets address bits 7–0 |
| 1 | address bits 11–8 (high nibble reads 0) | sets address bits 11–8 from the low nibble; the high nibble is dropped |
| 2 | control register at the address (4.3) | control register at the address (4.3) |
| 3 | palette entry at the address (4.4) | palette entry at the address (4.4) |

Any access to port 0 or 1, read or write, puts the byte position back to 0 without moving
the address. Reading port 0 or 1 is therefore a way to restart an R-G-B sequence.

### 4.3 Control registers (port 2)

How many bytes one access takes depends on the address:

| Address | Bytes per entry | Contents |
|---|---|---|
| $100, $101 | 3 | cursor colours |
| $20E, $20F | 3 | (wide registers) |
| $300–$30F | 3 | window-type table (24-bit entries, see below) |
| $200 | 1 | ID — always reads $2A, writes ignored **[compat]** |
| $220 | 1 | revision — always reads $0A, writes ignored **[compat]** |
| $201–$203, $205–$20D | 1 | byte registers |
| all other addresses (including $204) | — | no register |

At an address with no register, a read returns 0, a write is ignored, and neither the
address nor the byte position changes. **[compat]**

At a register address the access always counts toward the sequence (4.5), including the ID
and revision registers.

- Byte registers: a write stores the value, a read returns it.
- Cursor colours and $20E/$20F: three independent bytes per entry, selected by the byte
  position (0 = red … 2 = blue). Each byte reads back what was last written to that byte;
  writing one byte does not change the others.
- Window-type table: entries change only as a whole. Writing byte 0 starts a fresh entry in
  the latch (the other two bytes of the latch become 0); writes to positions 1 and 2 fill in
  the latch; the write to position 2 commits the latch to the table. A sequence broken off
  before position 2 (for example by reloading the address) leaves the stored entry
  unchanged. Reading at position 0 copies the stored entry into the latch, and every read
  returns the latch byte for the current position. Reads and writes share the one latch, so
  a mix of the two sees whatever the latch holds. **[compat]**

### 4.4 Palette (port 3)

Every palette access, valid or not, counts toward a three-byte sequence (4.5).
- Address below 528 ($210): the byte at (entry = address, colour = position) is written or
  read; a write's stored value is the value written.
- Address $210 or above: writes are ignored, reads return 0, but the sequence still
  advances. **[compat]**

### 4.5 Sequencing

After a counted access in an entry of n bytes, the byte position goes up by one; when it
reaches n it goes back to 0 and the address goes up by one, wrapping from $FFF to $000.

So byte registers advance the address after every access; wide registers and the palette
after every third.

### 4.6 Bus mappings (for context)

On colour CPU boards the ports are at $02018100–$02018103 (port = low two address bits). On
the NeXTdimension they are at $FF200000 with a port every four bytes (port = address bits
3–2); wider accesses use the top byte of the bus value.

## 5. How MacXT uses it

`BoardRegisters` (colour machines) and the `NeXTdimension` module each own a `Bt463` and
forward byte accesses to it. Nothing reads the palette to draw the screen.

## 6. Test vectors

`w(p, v)` writes v to port p, `r(p)` reads port p. "addr" is the value read back through
ports 0/1.

| # | Steps | Expected |
|---|---|---|
| 1 | fresh: r(0), r(1) | 0, 0 |
| 2 | w(0,$34) w(1,$F2) ; r(0) r(1) | $34, $02 |
| 3 | addr $200: r(2) | $2A; addr then $201 |
| 4 | addr $220: w(2,$55); addr $220 again; r(2) | $0A |
| 5 | addr $204: r(2) twice; w(2,9) | 0, 0; addr still $204 |
| 6 | addr $203: w(2,$5A); addr $203; r(2) | $5A; addr afterwards $204 |
| 7 | addr $100: w(2,1) w(2,2) w(2,3); addr $100; r(2)×3 | 1, 2, 3; addr afterwards $101 |
| 8 | addr $300: w(2,$11) w(2,$22) w(2,$33); addr $300; r(2)×3 | $11, $22, $33 |
| 9 | after 8: addr $300; w(2,$AA) w(2,$BB); addr $300; r(2)×3 | $11, $22, $33 (broken write not committed) |
| 10 | addr $010: w(3,$10) w(3,$20) w(3,$30); addr $010; r(3)×3 | $10, $20, $30; addr $011 |
| 11 | addr $20F: w(3,1)…w(3,6); addr | $211; entry $20F reads 1, 2, 3 |
| 12 | addr $FFF: w(3,7)×3; addr | $000 |
| 13 | addr $010: w(3,9); r(0); w(3,8); addr $010; r(3) | 8 (reading port 0 restarted the sequence at red) |
| 14 | `readByte($104)` / `writeByte(_, register: $107)` | same as ports 0 and 3 |
| 15 | addr $230: r(3)×3 | 0, 0, 0; addr $231 |

## 7. Not modelled

Pixel data paths, overlays, cursor drawing, the colour actually shown on screen, chip
timing.
