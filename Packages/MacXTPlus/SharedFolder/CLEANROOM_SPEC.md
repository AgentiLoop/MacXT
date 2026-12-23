# SharedFolder: specification

Written for MacXT in December 2026 from RFC 1094 (NFS version 2; appendix A the mount protocol), RFC 1057 and
NeXT's autonfsmount(8). The idea, sharing a folder by NFS through NetInfo's /mounts, is MacXT2's (d7c9f2e),
whose FileServer.swift the author had read; no code was taken.

## 1. What it is
The guest finds one folder of the Mac's as /Net/mac/Shared. Which folder, and whether it is read-only, may
change at any time. A folder that is not there is looked for again at each call.

## 2. Files
A handle holds the file's volume, its number there and when it was made. The Mac finds the file by them
(fsgetpath), so a handle lasts through renames and restarts. Volumes without lasting numbers (exFAT) have a
table of places instead, good for one run. A path not inside the folder is a stale handle. Symbolic links
are never followed: the guest gets their text.

## 3. Names
Unicode on the Mac, NeXTSTEP's encoding on the NeXT. A character it lacks is `=HEX=`; that comes back as
the character. The Mac's housekeeping files (.DS_Store and the like) are not listed, and do not keep a folder from being removed.

## 4. Rights
All users of the NeXT are the Mac's user: the owner's permissions are shown for everyone, the caller as the
owner. A file made without write permission can still be filled by who made it.

## 5. Procedures
All of version 2. Transfers of 8 KB; sizes and space stop at 2 GB. READDIR goes by the files' numbers, so a
reader goes on in the right place though files came or went.

## 6. Not there
Locks, devices and pipes. A file the NeXT removes while it has it open stays on the Mac as `.nfsXXXX` until
the NeXT lets go of it: that is NeXTSTEP's doing.
