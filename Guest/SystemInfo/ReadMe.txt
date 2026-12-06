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

CPU Benchmark (Command-B)
-------------------------
First start the desired board with Super Charger Off and choose Run CPU
Benchmark. This saves an Off baseline in your guest home directory. Restart
that same board at 2x or 4x and run again, with the same disk, screen and other
settings. Close other guest programs before each measurement.

The benchmark executes a fixed integer workload in the guest, checks its
32-bit result, and takes the median of three guest-clock measurements after
warm-up. It says "CPU speed verified" only when the measured speedup relative
to the matching Off baseline is within +/-15% of the selected multiplier.
Samples with more than 10% spread are rejected. Missing baselines, timer or
checksum failures and mismatches say "CPU speed not verified" instead.
Off saves a baseline; it does not claim to verify acceleration by itself.

Baselines are stored as ~/.MacXT-CPU-Benchmark-v1-* and matched to the CPU,
board, RAM and display configuration. Rerun Off after changing MacXT versions
or other settings. The window is busy while the short benchmark runs.
Host elapsed time is reported separately, including timing-request overhead;
it is not used to decide whether guest CPU speed matches the multiplier.
This verifies this workload's guest throughput, not physical MHz, a promised
host speedup, or every application's performance.
For terminal use: SystemInfo.app/SystemInfo --benchmark
For workload and comparison checks: SystemInfo.app/SystemInfo --benchmark-self-test

Copy (Command-C) puts the configuration report on the NeXTSTEP pasteboard and
asks MacXT to put the same configuration report on the Mac clipboard.
Benchmark results are shown separately and are not included in Copy.


Build with NEXTSTEP Developer tools, from this directory:
    mkdir SystemInfo.app
    cc -O -Wall -sectcreate __ICON __header SystemInfo.iconheader \
       -sectcreate __ICON app SystemInfo.tiff -segprot __ICON r r \
       -o SystemInfo.app/SystemInfo SystemInfo.m -lNeXT_s -lsys_s

The original magnifying-glass icon is generated on the host with
    python3 MakeIcon.py SystemInfo.tiff
The private gateway service on TCP port 3334 sends a bounded UTF-8 report and
closes. Port 3335 accepts "COPY" to copy MacXT's own configuration report, or
"TIME" to return host monotonic seconds for the benchmark. Guest text never
reaches the Mac clipboard. These services do not execute guest commands or
write guest files. No Internet connection is required.
