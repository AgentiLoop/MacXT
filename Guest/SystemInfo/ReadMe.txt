MacXT System Info
by Todd Bruss
Copyright (c) 2026 AgentiLoop.ai. MIT License: see LICENSE.txt.
Written from scratch on macOS. Supports NeXTSTEP 3.3 and OPENSTEP 4.2 on
68k, and is designed to work with the MacXT emulator only.

Open SystemInfo.app from MacXT Tools, or copy it to your Apps folder.
Use the updated MacXT with Machine > Network enabled. Refresh (Command-R)
reads the configuration of the running machine, not next-start settings.

Shows CPU, board, Super Charger, installed RAM, FPU, CPU-board video RAM,
configured network link speed, screen size and colors, and NeXTdimension video
RAM, screen and colors when installed. Network speed is configured bandwidth,
not measured throughput.
The CPU MHz equivalent describes MacXT's fixed four-clocks-per-instruction
model: it is not measured hardware frequency or host execution speed.
RAM, video RAM and bus speeds are shown as the Super Charger transfer budget,
not physical MHz. The peripheral timebase stays fixed.

CPU and Disk Benchmark (Command-B)
----------------------------------
Choose Run Benchmark. The first line shows the running CPU setting: 1x
(Super Charger Off), 2x or 4x. The CPU workload runs inside this guest,
checks its result, and uses the median of three runs.

Run once at 1x to save a baseline, then restart the same configuration at
2x or 4x and run again. Measured CPU shows the guest-time ratio against
that baseline beside the expected setting, with a +/-15% tolerance.
Existing matching baselines from the original CPU benchmark still work.
Without a baseline, the running setting and elapsed time are still shown;
no measured ratio is invented. Host elapsed time and its ratio are separate
from guest CPU throughput and are not a promised real-time speedup.

Disk speed in the report is the running 1x/2x/4x SCSI DMA work budget,
not measured throughput. The two bottom rows show disk read and write
measurements after Run Benchmark; no panel opens. The disk benchmark writes a
private 10 MiB temporary file in your home directory, flushes it with fsync, then
reads it back and verifies every byte. It never writes a raw disk and
unlinks the temporary file immediately so interruption leaves no file.

Disk MiB/s uses host monotonic time, including timing-request overhead.
Reads can be cached; writes include fsync. These are file-I/O measurements
at the running setting, not proof of a 2x/4x physical-disk speedup.
The window is busy while the benchmark runs. Failures are shown explicitly.
For terminal use: SystemInfo.app/SystemInfo --benchmark

Copy (Command-C) puts the same complete report on the NeXTSTEP pasteboard and
Mac clipboard: configuration, all four disk status/results rows, and the latest
CPU and disk benchmark output, including timing and verification notes. Before
running a benchmark, Copy includes the disk prompts and a CPU not-run status.

Build with NEXTSTEP Developer tools, from this directory:
    mkdir SystemInfo.app
    cc -O -Wall -sectcreate __ICON __header SystemInfo.iconheader \
       -sectcreate __ICON app SystemInfo.tiff -segprot __ICON r r \
       -o SystemInfo.app/SystemInfo SystemInfo.m -lNeXT_s -lsys_s

The original magnifying-glass icon is generated on the host with
    python3 MakeIcon.py SystemInfo.tiff
The private gateway service on TCP port 3334 sends a bounded UTF-8 report and
closes. Port 3335 accepts "COPY" for legacy host-only copies, "COPY <bytes>"
followed by a newline and up to 8192 bytes of UTF-8 report text for complete
copies, "TIME" for host monotonic seconds, and "BENCH" for the isolated CPU
check. Complete copies include guest-generated text on the Mac clipboard.
These services do not execute guest commands or write guest files.
No Internet connection is required.
