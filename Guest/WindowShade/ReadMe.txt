MacXT Window Shade
by Todd Bruss
Copyright (c) 2026 AgentiLoop.ai. MIT License: see LICENSE.txt.
Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 on 68k,
and designed to work with the MacXT emulator only.

Open WindowShade.app from MacXT Tools, or copy it to your Apps folder.
While it runs, double-click the title bar of any application's window,
panel, tool palette or menu and it rolls up into its title bar.
Double-click the rolled-up title bar to roll it down again. Unshade All
(Command-U) rolls every window down; so do Hide and Quit. Windows are not
rolled up while Window Shade is hidden: miniaturize its small window to
keep it out of the way. Its own menu sits at the top right of the screen.
Rolling up and down plays a short swish; Sound Off in the menu silences it.

How it works: NeXTSTEP's window server lets one application order another
application's windows in and out and read their pixels, but not resize
them. A shaded window is therefore ordered out, and a window of Window
Shade's showing a copy of its title bar takes its place. The copy is a
picture: its buttons do nothing, and dragging it does not move the window.
If the application orders a shaded window in again by itself, or closes
it, the copy goes away within a second; a rolled-up menu or palette that
hides when its application is not active therefore comes back down when
the application is next activated. Window Shade's own windows and windows
without a title bar are never shaded.

Clicks in other applications' windows are not sent to Window Shade, so it
looks at the mouse 25 times a second. If a double-click also switches
applications, the first one may only activate the window: double-click
again.

Build with NEXTSTEP Developer tools, from this directory:
    pswrap -h WindowShadeWraps.h -o WindowShadeWraps.c WindowShadeWraps.psw
    mkdir WindowShade.app
    cc -O -Wall -sectcreate __ICON __header WindowShade.iconheader \
       -sectcreate __ICON app WindowShade.tiff -segprot __ICON r r \
       -o WindowShade.app/WindowShade WindowShade.m WindowShadeWraps.c \
       -lNeXT_s -lsys_s
    strip WindowShade.app/WindowShade
    cp ShadeUp.snd ShadeDown.snd WindowShade.app
(strip drops the 450 KB symbol table, which would not fit on the floppy.)

The icon and the sounds are generated on the host with
    python3 MakeIcon.py WindowShade.tiff
    python3 MakeSound.py ShadeUp.snd ShadeDown.snd
