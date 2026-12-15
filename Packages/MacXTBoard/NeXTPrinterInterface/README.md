# NeXTPrinterInterface

## Contract-model validation — cycle 46

The production register implementation was inspected against the checked-in
`CLEANROOM_SPEC.md:73–115`. No discrepancy was demonstrated, so production code
was left unchanged rather than given a cosmetic redesign.

`Tests/NeXTPrinterInterfaceTests/PrinterContractTests.swift` adds an independent
byte-register model of the documented contract. It uses an eight-byte array and
a separate write-only command rather than the production flag types and command
dispatch enum. A paired driver compares public reads, exceptions and interrupt
bits after each operation. Inspection reads use copies so they do not acknowledge
the live device's data.

Coverage:
- Every one of the 256 transmitter input bytes crossed with all 256 commands,
  two distinct long payloads and reads of each data lane.
- Every input byte for each of the three CSR writes, starting with simultaneous
  data-available, data-overrun and DMA-underrun state, followed by acknowledgements.
- 16,384 deterministic mixed operations: CSR/command/data-byte writes, long writes,
  reads, resets, enable changes and both supported and unsupported commands.
- Periodic retained-copy mutation checks, reset of the write-only command, and
  preservation of a nonzero pattern of unrelated board interrupt bits.

The model deliberately preserves compatibility behavior such as whole-interface
reset when transmit enable falls and replication of byte writes to every data
lane. It does not reinterpret these as hardware defects.

Validation:
- Three new focused Debug tests passed (5.308 seconds for the longest test).
- Full MacXTBoard Debug and Release test commands passed.
- All 397 reported root Release tests passed. The new package tests run in the
  separate Board suite; they do not increase this root count.
- Release MacXT product build passed (18.09 seconds).
- Swift analysis reported no issues in the new test file.
- Test commit: `ffa2f43`.
- Logs: `/tmp/macxt-c46-{printer,debug,release,root,app}.log`.

This adds regression evidence, not a production redesign or speedup. The oracle
comes from the repository's compatibility specification, not physical-printer
measurements or an independent hardware manual. Random sequences are deterministic
but not exhaustive state-space exploration. Printer DMA remains unsupported;
physical printing, real-guest workloads, allocation and CPU/power measurements
were not performed. No performance justification for changing this implementation
was established in this step.
