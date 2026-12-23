# MacXTBoard

NeXT's own board logic: DMA, KMS, ADB, timers, printer, TMC, the NextBus interface chip, the
board's glue around its serial controller and its DSP, and the facts of the four CPU boards
themselves (`NeXTcube`, `NeXTstation`).

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own. `NeXTInterfaceChip`, `NeXTSerial`,
`NeXTDSP`, `NeXTBoardFacts`, `NeXTcube` and `NeXTstation` came out of the machine when
MacXTCore was reorganised and were never packages of their
own: they have no `EXTRACTION.json` or `CLEANROOM_II.md`, and their `CLEANROOM_SPEC.md`
says which of their behaviour comes from a manufacturer's manual and which does not.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTBoard | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `NeXTOpticalController` | `NeXTOpticalController/` | Optical storage processor: its registers and the block store the NeXTcube's ROM tests; and the NeXTcube's optical disk drive, if the machine has it | — | `OpticalECC` (MacXTChips), `EmulatorMedia` (MacXTHost) |
| `NeXTDMA` | `NeXTDMA/` | The board's DMA controller: twelve channels' registers, and the transfers of SCSI, floppy, Ethernet, sound out, DSP, SCC, optical and the video retrace | `NeXTKMS`, `NeXTOpticalController` | `Intel82077` (MacXTChips), `MB8795Ethernet` (MacXTChips) |
| `NeXTKMS` | `NeXTKMS/` | Keyboard/mouse/sound (KMS) interface, sound output timing, volume | — | `EmulatorAudio` (MacXTHost) |
| `NeXTADB` | `NeXTADB/` | ADB controller of the turbo boards, with no device on its bus | — | — |
| `NeXTHardclock` | `NeXTHardclock/` | The system timer: a 16-bit counter of microseconds with its interrupt | — | — |
| `NeXTPrinterInterface` | `NeXTPrinterInterface/` | NeXT laser printer interface, with no printer connected | — | — |
| `NeXTTurboMemoryController` | `NeXTTurboMemoryController/` | Turbo memory controller (TMC) register bank | — | — |
| `NeXTInterfaceChip` | `NeXTInterfaceChip/` | `InterfaceChip`: the NeXTcube CPU board's NextBus interface chip (Control and ID registers at $02020000, the registers it shows the NextBus at $F0FFFFE8) and which addresses are the NextBus's | — | — |
| `NeXTSerial` | `NeXTSerial/` | `SerialPorts`: the board's glue around the Z8530 (port order, clock-select byte, interrupt bit) | — | `Z8530` (MacXTChips) |
| `NeXTDSP` | `NeXTDSP/` | `DSPBoard`: the board's side of the DSP56001 (host port, SCR2 bits, memory switch, DMA bytes, CPU interrupt routing) | `NeXTDMA` | `DSP56003` (external, `../DSP56003`), `EmulatorAudio` (MacXTHost) |
| `NeXTBoardFacts` | `NeXTBoardFacts/` | `BoardFacts`: the value that says what differs between the CPU boards; a machine reads one when it is made | — | — |
| `NeXTcube` | `NeXTcube/` | `CubeBoard`: the facts of the NeXTcube and NeXTcube Turbo (memory, video address, NextBus, SCR1, identity bytes…) and their 2-bit gray picture | `NeXTBoardFacts` | — |
| `NeXTstation` | `NeXTstation/` | `StationBoard`: the facts of the NeXTstation Color and NeXTstation Turbo Color, where their colour registers answer, and their 12-bit colour picture | `NeXTBoardFacts` | — |

Package dependencies: `MacXTChips`, `MacXTHost`, `../../../DSP`.

Used by other packages: only the machine (MacXTMachine), which uses every module. The app (MacXTCore) uses none of them directly.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

## Performance

Opt-in benchmarks (release build, checksums must not change):

```
MACXT_DMA_BENCHMARK=1 MACXT_KMS_BENCHMARK=1 MACXT_BURST_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --no-parallel --filter Benchmark
```

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| DMA traffic: 4 MiB SCSI each way, DSP each way | 81 ms | 51 ms | SCSI burst FIFO in fixed storage with a head index; DSP byte reads its channel once |
| DMA register decode ×163,840 | 2.83 ms | 0.54 ms | One table load instead of a 12-channel search |
| KMS sound, plain / de-emphasis / doubled with de-emphasis ×4,000 | 10.1 / 12.9 / 25.3 ms | 7.4 / 7.9 / 15.2 ms | Settings and filters in locals; output sized up front |

### SCSI word-copy follow-up

The burst FIFO retains its array-backed value semantics and head/tail indices. Four-byte
RAM transfers now use contiguous buffer copies instead of four separate indexed assignments.
The controller's burst limits, chaining and interrupt paths are unchanged.

Local Release measurements, with the same benchmark workload and unchanged checksums:

| Benchmark | Baseline | Word-copy implementation |
| --- | --- | --- |
| Burst storage, median of five samples, 250,000 iterations | 2.739 ms | 2.555 ms; repeat run 2.639 ms |
| Combined SCSI/DSP DMA traffic | 49.886 ms | 47.356 ms; repeat run 46.273 ms |

These are isolated timings, not whole-emulator speedups. The burst median improved by
approximately 3.6–6.7% in these runs; more sampling is needed to establish a stable gain.
An inline SIMD32 storage experiment was rejected: its burst median was 5.156 ms and
combined traffic took 56.903 ms.

Regression coverage includes queue compaction, copy isolation, offsets, sentinel bytes,
partial receive bursts, short RAM and bus faults, chained buffers, and send backpressure
with burst budgets of 1, 64 and 128. The Board Release tests and the MacXT Release
executable build passed. No guest boot or end-to-end performance measurement was performed.
### Muted KMS output follow-up

When KMS is muted and de-emphasis is disabled, output is filled with silence instead
of decoding and processing each input sample. Enabled de-emphasis still processes
samples while muted to preserve filter history. DMA scheduling is unchanged.

Run the opt-in benchmark with `MACXT_KMS_MUTED_BENCHMARK=1 swift test -c release --filter kmsMutedBenchmark`.
Each timing is the median of seven samples of 4,000 DMA batches with 2 KiB of sample
input per batch, including sink draining and checksum calculation.

| Muted mode | Baseline | Candidate | Confirmation |
| --- | --- | --- | --- |
| Normal, filter off | 4.722 ms | 0.857 ms | 0.885 ms |
| Doubled with silence, filter off | 8.373 ms | 1.360 ms | 1.380 ms |
| Normal, filter on | 4.651 ms | 4.645 ms | 4.709 ms |
| Doubled with silence, filter on | 8.387 ms | 8.395 ms | 8.511 ms |

Checksums, sample counts and DMA request counts passed. Regression coverage includes
all four modes, partial frames, nonzero slice offsets, channel gains, mute transitions,
filter history, direct output commands, interrupt state and DMA timing. Debug and
Release Board tests and the root Release MacXT product build passed. These are local
microbenchmarks, not measured guest-throughput, CPU-utilization or power savings.
No improvement is claimed for enabled filters.



See `../README.md` for how the packages fit together and how to move a module.