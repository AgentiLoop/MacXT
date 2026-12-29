MacXT Shared Clipboard
by Todd Bruss
Copyright (c) 2026 AgentiLoop.ai. GPL-2.0-or-later license: see LICENSE.txt.
Written from scratch on macOS for NeXTSTEP 3.3 and OPENSTEP 4.2 on 68k,
and designed to work with the MacXT emulator only.

What you copy on the Mac can be pasted here, and what you copy here on the
Mac: text, styled text and pictures. MacXT needs Machine > Network and
Machine > Shared Clipboard on, as they are at first.

Open SharedClipboard.app once, also from this disk, and choose Turn On. It
is on from then on, also after you log in again. To turn it off, open it
again and choose Turn Off.

The Mac's clipboard comes over when MacXT's window comes to the front. What
is copied here goes to the Mac after Command-c or Command-x, and when the
window is left. Characters NeXTSTEP does not have become others or question
marks, and fonts become the Helvetica, Times or Courier most like them.
What a password manager on the Mac marks as secret stays there.

How it works: turned on, it copies itself to the folder .MacXTClipboard in
your home folder and has loginwindow start it before the Workspace Manager
(the default "Workspace" of loginwindow). Turned off, it removes both.
If another program is started that way already, it leaves that alone, and
is on until you log out.

To build it, with the Developer tools:
    cc -O -Wall -sectcreate __ICON __header SharedClipboard.iconheader \
       -sectcreate __ICON app SharedClipboard.tiff -segprot __ICON r r \
       -o SharedClipboard.app/SharedClipboard SharedClipboard.m \
       -lNeXT_s -lsys_s
    strip SharedClipboard.app/SharedClipboard
