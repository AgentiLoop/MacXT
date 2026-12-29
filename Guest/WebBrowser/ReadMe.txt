MacXT Tools

WebBrowser.app, SystemInfo.app, WindowShade.app and SharedClipboard.app
by Todd Bruss
Copyright (c) 2026 AgentiLoop.ai. GPL-2.0-or-later license: see LICENSE.txt.
Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 on 68k,
and designed to work with the MacXT emulator only. WebBrowser and
SystemInfo talk to services that MacXT provides on its private network.

SystemInfo.app by Todd Bruss shows the running CPU, RAM, FPU, video RAM,
network link speed, screens and their colors. Enable Machine > Network
in the updated MacXT; Refresh reads the running configuration and Copy
puts the report on both the NeXTSTEP and Mac clipboards. Run Benchmark
measures CPU elapsed time and boot-disk and mounted SSD file I/O, without
saved baseline comparisons or acceleration multipliers.
See Source/SystemInfo/ReadMe.txt for details and build instructions.

WindowShade.app rolls windows up: while it runs, double-click the title
bar of any application's window, panel, tool palette or menu and it rolls
up into its title bar; double-click the rolled-up bar to roll it down. Unshade All
(Command-U) and Quit roll every window down; it keeps working while hidden.
See Source/WindowShade/ReadMe.txt for details and build instructions.

SharedClipboard.app lets you paste here what you copied on the Mac, and the
other way round: open it once and choose Turn On.
See Source/SharedClipboard/ReadMe.txt for details and build instructions.

WebBrowser.app is a web browser for NeXTSTEP 3.3 and OPENSTEP 4.2 running in
MacXT. Copy it to
your Apps folder, or start it from this disk. It shows pages that the Mac
renders with WebKit: MacXT's network must be on (Machine > Network).

Type an address or some words to search for in the field and press Return.
Click and type in the page as usual. The arrow keys and the Up and Down
buttons scroll. Files the page downloads are saved in ~/Downloads; when a
page asks for a file to upload, an Open panel lets you choose it.
A page's own Copy buttons, and Copy (Command-c) for what is selected in the
page, put the text on the NeXTSTEP pasteboard.
Live Page in the menu (Command-l), on at first, has the Mac show the page
itself in this window, at the Mac's full speed, detail and colors; the wheel
or trackpad scrolls it. Windows in front of it stay in front. With it off,
and while a window is dragged, pictures of the page are drawn in NeXTSTEP.
So they are with NeXT Fonts or less Text Smoothing; choose Mac and 100% to
have the page itself back. The page has all the colors the screen can show.
Text Smoothing in the menu sets how much of the Mac's antialiasing of text
is kept, from 100% to Off.

The Source folder has what it is built from, with the Developer tools:
    pswrap -a -h WebBrowserWraps.h -o WebBrowserWraps.c WebBrowserWraps.psw
    cc -O -sectcreate __ICON __header WebBrowser.iconheader \
       -sectcreate __ICON app WebBrowser.tiff -segprot __ICON r r \
       -o WebBrowser.app/WebBrowser WebBrowser.m WebBrowserWraps.c \
       -lNeXT_s -lsys_s
    strip WebBrowser.app/WebBrowser

WebBrowser was written by Todd Bruss.
The Source folder's LICENSE.txt is the same GPL-2.0-or-later license.
