#!/bin/zsh
# Pinned, offline-only NEXTSTEP/OPENSTEP checker; never use the host's fsck.
set -euo pipefail
cd "$(dirname "$0")/.."
revision=1ccaa87c6f9e3c601f364ff108c0b319dc168017
checksum=f29b6f9405133a667654621f996c83a241735cb9c8cb07ceb21326f461483de2
work="$PWD/.build/nextufs-$revision"
mkdir -p "$work" "$PWD/.build/first-aid"
if [[ ! -f "$work/source.tar.gz" ]]; then
    curl --fail --location --max-time 120 "https://codeload.github.com/ostrich/nextufs/tar.gz/$revision" -o "$work/source.tar.gz"
fi
printf '%s  %s\n' "$checksum" "$work/source.tar.gz" | shasum -a 256 -c -
if [[ ! -d "$work/source" ]]; then
    mkdir "$work/source"
    tar -xzf "$work/source.tar.gz" --strip-components=1 -C "$work/source"
fi
# EUCLEAN has no Darwin errno. A distinct private value preserves its distinction
# from EIO inside nextufs; it is never passed to a Darwin system call.
make -C "$work/source" WITH_FUSE=0 -j4 \
    CC='cc -arch arm64 -arch x86_64 -DEUCLEAN=117 -Wno-macro-redefined' \
    CFLAGS='-O2 -std=gnu99 -Wall -Wextra' nextufs
cp "$work/source/build/bin/fuse-0/nextufs" .build/first-aid/nextufs
cp "$work/source/LICENSE" .build/first-aid/nextufs-LICENSE.txt
codesign --force --sign - .build/first-aid/nextufs
