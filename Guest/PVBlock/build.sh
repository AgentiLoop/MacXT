#!/bin/sh
# Run inside NeXTSTEP 3.3 with its Developer tools installed/mounted.
set -e
cd "`echo "$0" | sed 's|/[^/]*$||'`"
cc -DKERNEL -DMACH_USER_API -DMACH -Wall -O -c pvblock.c -o pvblock.o
echo 'CALL pv_init 0' > LoadCommands
: > UnloadCommands
kl_ld -n MacXTPV -l LoadCommands -u UnloadCommands -i instance \
    -d pvblock_loadable -o pvblock_reloc pvblock.o
