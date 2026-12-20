#!/bin/zsh
# guest-build.sh SOURCE_DIR OUTPUT_DIR 'COMMANDS'
#
# Compiles a guest tool from the Mac with NeXT's own compiler, no window and no typing:
#   1. clones boot/macxt-dev/hd-dev.img (NeXTSTEP 3.3 with the Developer links) to a work folder,
#   2. writes SOURCE_DIR into the clone as /ws with the nextufs helper, plus a one-shot
#      /etc/rc.local hook and a fixed network setting (windowless runs have no network),
#   3. boots it windowless with the NEXTSTEP 3.3 Developer CD; the hook mounts the CD at
#      /NEXTSTEP_Dev_3.3, runs COMMANDS in /ws and tars /ws up,
#   4. copies the tar out of the disk image and unpacks it in OUTPUT_DIR.
# The binaries are m68k Mach-O and run on NeXTSTEP 3.3 and OPENSTEP 4.2.
# Example:
#   Guest/guest-build.sh Guest/WindowShade /tmp/ws-out \
#     'cc -O -Wall -o probe probe.m -lNeXT_s -lsys_s'
set -euo pipefail
[[ $# -eq 3 ]] || { print -u2 "usage: $0 SOURCE_DIR OUTPUT_DIR 'COMMANDS'"; exit 64; }
source_dir=${1:A} output=${2:A} steps=$3
root=${0:A:h:h}
nextufs=$root/.build/first-aid/nextufs
ufs=$root/boot/harness/ufs.py
macxt=${MACXT:-$root/.build/MacXT.app/Contents/MacOS/MacXT}
rom=${MACXT_ROM:-$HOME/Downloads/NeXTROMS/68040 (turbo)/Rev_3.3_v74.BIN}
cd_image=${MACXT_DEV_CD:-$HOME/Downloads/NeXTSTEP33/developer.iso}
base=${MACXT_DEV_DISK:-$root/boot/macxt-dev/hd-dev.img}
for f in $nextufs $macxt $rom $cd_image $base; do [[ -e $f ]] || { print -u2 "missing: $f"; exit 1; }; done

work=$(mktemp -d /tmp/guest-build.XXXXXX)
disk=$work/hd.img
cp -c $base $disk
$nextufs fsck -y $disk > $work/fsck.log 2>&1 || true
$nextufs fsck -y $disk >> $work/fsck.log 2>&1 || true

# The hook runs once: it puts the original rc.local back before doing anything else.
python3 $ufs $disk cat /private/etc/rc.local > $work/rc.local.orig
python3 $ufs $disk cat /private/etc/hostconfig | sed -e 's/^HOSTNAME=.*/HOSTNAME=guestbuild/' \
    -e 's/^INETADDR=.*/INETADDR=10.7.4.20/' -e 's/^ROUTER=.*/ROUTER=-NO-/' \
    -e 's/^IPNETMASK=.*/IPNETMASK=255.255.255.0/' -e 's/^TIME=.*/TIME=-NO-/' > $work/hostconfig
cat > $work/build.sh <<EOF
#!/bin/sh
cp /ws.rc.local /etc/rc.local
exec > /ws.log 2>&1
mkdir /NEXTSTEP_Dev_3.3 2>/dev/null
/etc/mount -r -t 4.3 /dev/sd1a /NEXTSTEP_Dev_3.3
cd /ws
(
$steps
)
echo "== status \$?"
cd /ws && tar cf /ws.tar .
sync
echo "== done"
sync
EOF
print 'sh /ws.build.sh' | cat $work/rc.local.orig - > $work/rc.local.hook

$nextufs mkfile --mkdir $disk /ws
$nextufs mkfile --chmod $disk /ws 0777
for f in $source_dir/*(.); do $nextufs mkfile --from-file $disk /ws/${f:t} $f; done
$nextufs mkfile --from-file $disk /ws.build.sh $work/build.sh
$nextufs mkfile --from-file $disk /ws.rc.local $work/rc.local.orig
$nextufs mkfile --overwrite $disk /private/etc/rc.local "$(cat $work/rc.local.hook)"
$nextufs mkfile --overwrite $disk /private/etc/hostconfig "$(cat $work/hostconfig)"

# 'c' skips the wait for a parent NetInfo server; harmless if there is no wait.
print 'wait 120000\nkey 33\nwait 20000\nkey 33\nwait 20000\nkey 33' > $work/keys.script
$macxt --windowless --rom $rom --turbo --color --hd $disk --cd $cd_image \
    --script $work/keys.script --instructions 40000000000 --screenshot $work/end.png > $work/run.log 2>&1 &
emulator=$!
trap 'kill $emulator 2>/dev/null || true' EXIT
print "building in the guest (work folder $work)..."
while kill -0 $emulator 2>/dev/null; do
    sleep 10
    python3 $ufs $disk cat /ws.log 2>/dev/null | grep -q '^== done' && break
done
sleep 5
kill $emulator 2>/dev/null || true
wait $emulator 2>/dev/null || true
python3 $ufs $disk cat /ws.log 2>/dev/null || { print -u2 "the guest never ran the build; see $work/run.log and $work/end.png"; exit 1; }
mkdir -p $output
python3 $ufs $disk cat /ws.tar > $work/ws.tar
tar -xf $work/ws.tar -C $output
python3 $ufs $disk cat /ws.log | grep -q '^== status 0$' || { print -u2 "build failed"; exit 1; }
rm -rf $work
print "output in $output"
