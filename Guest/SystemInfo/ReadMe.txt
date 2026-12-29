MacXT System Info
by Todd Bruss
Copyright (c) 2026 AgentiLoop.ai. GPL-2.0-or-later license: see LICENSE.txt.
Written from scratch on macOS. Supports NeXTSTEP 3.3 and OPENSTEP 4.2 on
68k, and is designed to work with the MacXT emulator only.

Open SystemInfo.app from MacXT Tools, or copy it to your Apps folder.
Use the updated MacXT with Machine > Network enabled. Refresh (Command-R)
reads the configuration of the running machine, not next-start settings.

Shows the running machine's CPU, board, installed RAM, FPU, CPU-board video
RAM, configured network link speed, screen size and colors, and NeXTdimension
video RAM, screen and colors when installed. Network speed is configured
bandwidth, not measured throughput.

CPU and Disk Benchmark (Command-B)
----------------------------------
Choose Run Benchmark. The CPU workload runs inside this guest, checks its
result, and reports guest elapsed time as the median of three runs. Host
elapsed time is reported separately when available and includes timing-request
overhead. No saved baseline or acceleration multiplier is used.

The four bottom rows show boot-disk and separate SSD read/write measurements
after Run Benchmark; no panel opens. The disk benchmark writes a private
10 MiB temporary file in your home directory and, when mounted, /pvdata.
It flushes writes with fsync, reads the file back, and verifies every byte
in a separate untimed pass. It never writes a raw disk and unlinks the
temporary file immediately so interruption leaves no file.
When the SSD is the root disk, its results are the Boot (HOME) measurements.

Disk MiB/s uses host monotonic time, including timing-request overhead.
Reads can be cached; writes include fsync. These are file-I/O measurements,
not a physical-disk speedup claim.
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
