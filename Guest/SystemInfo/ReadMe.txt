MacXT System Info
by Todd Bruss

Open SystemInfo.app from MacXT Tools, or copy it to your Apps folder.
Use the updated MacXT with Machine > Network enabled. Refresh (Command-R)
reads the configuration of the running machine, not next-start settings.

Shows CPU, board, Super Charger, installed RAM, FPU, CPU-board video RAM,
configured network link speed, screen size, and NeXTdimension video RAM/screen
when installed. Network speed is configured bandwidth, not measured throughput.
The CPU MHz equivalent describes MacXT's fixed four-clocks-per-instruction
model: it is not measured hardware frequency or host execution speed.
RAM, FPU, video RAM and bus clocks are not independently modeled; the app
says so instead of inventing speeds. The peripheral timebase stays fixed.

Build with NEXTSTEP Developer tools, from this directory:
    mkdir SystemInfo.app
    cc -O -Wall -sectcreate __ICON __header SystemInfo.iconheader \
       -sectcreate __ICON app SystemInfo.tiff -segprot __ICON r r \
       -o SystemInfo.app/SystemInfo SystemInfo.m -lNeXT_s -lsys_s

The original magnifying-glass icon is generated on the host with
    python3 MakeIcon.py SystemInfo.tiff
The private gateway
service on TCP port 3334 sends a bounded UTF-8 report and closes. It never
runs commands or writes guest files. No Internet connection is required.
