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

Copy (Command-C) puts the report on the NeXTSTEP pasteboard and asks MacXT
to put the same report on the Mac clipboard.

Build with NEXTSTEP Developer tools, from this directory:
    mkdir SystemInfo.app
    cc -O -Wall -sectcreate __ICON __header SystemInfo.iconheader \
       -sectcreate __ICON app SystemInfo.tiff -segprot __ICON r r \
       -o SystemInfo.app/SystemInfo SystemInfo.m -lNeXT_s -lsys_s

The original magnifying-glass icon is generated on the host with
    python3 MakeIcon.py SystemInfo.tiff
The private gateway service on TCP port 3334 sends a bounded UTF-8 report and
closes. Port 3335 accepts only the fixed request "COPY" and copies MacXT's own
report; guest text never reaches the Mac clipboard. Neither runs commands or
writes guest files. No Internet connection is required.
