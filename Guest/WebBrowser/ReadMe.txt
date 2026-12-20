MacXT Tools

WebBrowser.app, SystemInfo.app and WindowShade.app by Todd Bruss
Copyright (c) 2026 AgentiLoop.ai. MIT License: see LICENSE.txt.
Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 on 68k,
and designed to work with the MacXT emulator only. WebBrowser and
SystemInfo talk to services that MacXT provides on its private network.

SystemInfo.app by Todd Bruss shows the running CPU, Super Charger timing,
RAM, FPU, video RAM capacity/speed, network link speed, screens and their
colors. Enable Machine > Network in the updated MacXT; Refresh reads the
running configuration and Copy puts the report on both the NeXTSTEP and
Mac clipboards. RAM, video RAM and bus speeds are Super Charger transfer
budgets, and CPU MHz is an emulated timing equivalent, not measured clocks.
See Source/SystemInfo/ReadMe.txt for details and build instructions.

WindowShade.app rolls windows up: while it runs, double-click the title
bar of any application's window, panel, tool palette or menu and it rolls
up into its title bar; double-click the rolled-up bar to roll it down. Unshade All
(Command-U) and Quit roll every window down; it keeps working while hidden.
See Source/WindowShade/ReadMe.txt for details and build instructions.

WebBrowser.app is a web browser for NeXTSTEP 3.3 and OPENSTEP 4.2 running in
MacXT. Copy it to
your Apps folder, or start it from this disk. It shows pages that the Mac
renders with WebKit: MacXT's network must be on (Machine > Network).

Type an address or some words to search for in the field and press Return.
Click and type in the page as usual. The arrow keys and the Up and Down
buttons scroll. Files the page downloads are saved in ~/Downloads; when a
page asks for a file to upload, an Open panel lets you choose it.
Text Smoothing in the menu sets how much of the Mac's antialiasing of text
is kept, from 100% to Off.

The Source folder has what it is built from, with the Developer tools:
    cc -O -sectcreate __ICON __header WebBrowser.iconheader \
       -sectcreate __ICON app WebBrowser.tiff -segprot __ICON r r \
       -o WebBrowser.app/WebBrowser WebBrowser.m -lNeXT_s -lsys_s

WebBrowser was written by Todd Bruss.
The Source folder's LICENSE.txt is the same MIT License.
