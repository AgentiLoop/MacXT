# MC68HC68T1Clock

The Motorola MC68HC68T1 clock chip of a NeXT board: 32 bytes of RAM, in which NeXT's ROM keeps its
settings, and a clock, behind a serial line of one bit. See `CLEANROOM_II.md` for the chip and
`CLEANROOM_SPEC.md`, 3.2 and Part 5, for what the RAM holds.

`MACXT_RTC_LATCH_BENCHMARK=1 swift test -c release --filter rtcLatchBenchmark`, run in
`Packages/MacXTChips`, times how fast the registers are given the time.
