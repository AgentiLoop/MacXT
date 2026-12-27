# SharedFolder: specification

Written for MacXT in December 2026 from RFC 1094 (NFS version 2; appendix A the mount protocol), RFC 1057 and
NeXT's autonfsmount(8). The idea, sharing a folder by NFS through NetInfo's /mounts, is MacXT2's (d7c9f2e),
whose FileServer.swift the author had read. Since 24 December 2026 three things are done MacXT2's way or
by what the guests were seen to send, where a review had found them to be the Previous emulator's: files
kept open for writing (section 4), the files' numbers (section 2) and the attributes left alone (section 5).

## 1. What it is
The guest finds one folder of the Mac's as /Net/mac/Shared. Which folder, and whether it is read-only, may
change at any time. A folder that is not there is looked for again at each call.

## 2. Files
A handle holds the file's volume, its number there and when it was made. The Mac finds the file by them
(fsgetpath), so a handle lasts through renames and restarts. Volumes without lasting numbers (exFAT) have a
table of places instead, good for one run. A path not inside the folder is a stale handle. Symbolic links
are never followed: the guest gets their text.

The number the guest has for a file (32 bits, in its attributes and in a folder's list) is not the Mac's:
files are numbered from 1 on in the order they are first met, the shared folder first [MacXT2]. The
numbers are good for one run.

## 3. Names
Unicode on the Mac, NeXTSTEP's encoding on the NeXT. A character it lacks is `=HEX=`; that comes back as
the character. The Mac's housekeeping files (.DS_Store and the like) are not listed, and do not keep a folder from being removed.

## 4. Rights
All users of the NeXT are the Mac's user: the owner's permissions are shown for everyone, the caller as the
owner. A file made without write permission can still be filled by who made it: the file is kept open
for writing from its making, the latest 32 of them, and a file written to is kept open likewise [MacXT2;
RFC 1094, 3.3 "Permission Issues": a server is to let the owner get at a file whatever its
permissions]. No file's permissions are changed to
get at it: a file the Mac has made read-only is not written to (EACCES).

## 5. Procedures
All of version 2. Transfers of 8 KB; sizes and space stop at 2 GB (NEXTSTEP counts a file's bytes in a
signed 32 bits). READDIR goes by the files' numbers, so a reader goes on in the right place though files
came or went. An attribute to be left alone is 32 one-bits (RFC 1094, 2.3.6); measured on 24 December 2026:
that is what NEXTSTEP 3.3 and OPENSTEP 4.2 send for the mode with chgrp and cp -p, and for the size and
times with chmod, mkdir and a file's making. No 16-bit form was seen, and none is taken.

The mount export list accepts procedures 5 and 6, as pre2's
`Sources/NeXTNetwork/FileServer.swift:133–153` does. Both return the same `/Shared`
export when the folder exists, or an empty list when it does not. Other unknown
mount procedures remain unavailable.

## 6. Not there
Locks, devices and pipes. A file the NeXT removes while it has it open stays on the Mac as `.nfsXXXX` until
the NeXT lets go of it: that is NeXTSTEP's doing.
