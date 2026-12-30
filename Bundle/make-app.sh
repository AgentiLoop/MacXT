#!/bin/zsh
# Build MacXT.app as a Universal app. --release also notarizes, staples, and archives it.
# SIGN_ID and NOTARY_PROFILE may override the local signing credentials.
set -euo pipefail
cd "$(dirname "$0")/.."

release="${1:-}"
sign_id="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
if [[ "$release" == "--release" && ( -z "$sign_id" || "$sign_id" == "-" ) ]]; then
    echo "A release requires a Developer ID Application identity." >&2
    exit 1
fi

zsh Bundle/build-first-aid.sh
swift test -c release --filter webToolsImageMatchesGuestSource
swift build -c release --product MacXT --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/MacXT"
app=.build/MacXT.app
work=.build/icon
rm -rf "$app" "$work"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Licenses" "$work/AppIcon.iconset"

swift Bundle/MakeIcon.swift "$work/AppIcon.png"
for s in 16 32 128 256 512; do
    sips -z $s $s "$work/AppIcon.png" --out "$work/AppIcon.iconset/icon_${s}x${s}.png" > /dev/null
    sips -z $((s * 2)) $((s * 2)) "$work/AppIcon.png" --out "$work/AppIcon.iconset/icon_${s}x${s}@2x.png" > /dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"

cp "$bin" "$app/Contents/MacOS/MacXT"
cp .build/first-aid/nextufs "$app/Contents/MacOS/nextufs"
cp .build/first-aid/nextufs-LICENSE.txt "$app/Contents/Resources/Licenses/nextufs-LICENSE.txt"
cp Bundle/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/LICENSE"
cp NOTICE "$app/Contents/Resources/NOTICE"
# The floppy disk with the applications for the guest (Disk > Insert MacXT Tools Disk).
cp Guest/MacXTTools.img "$app/Contents/Resources/MacXTTools.img"
# Bundle notices from the exact dependency revisions used by this build, not sibling checkouts.
python3 - "$app/Contents/Resources/Licenses" <<'PY'
import json
import pathlib
import shutil
import subprocess
import sys

licenses = pathlib.Path(sys.argv[1])
resolved = pathlib.Path('Package.resolved')
shutil.copy2(resolved, licenses / 'Package.resolved')
index = ['Swift packages included in this release', '']
for pin in json.loads(resolved.read_text())['pins']:
    identity = pin['identity']
    revision = pin['state']['revision']
    checkout = pathlib.Path('.build/checkouts') / identity
    actual = subprocess.check_output(['git', '-C', str(checkout), 'rev-parse', 'HEAD'], text=True).strip()
    if actual != revision:
        raise SystemExit(f'{identity}: checkout {actual} differs from pin {revision}')
    url = pin['location'].removesuffix('.git')
    index.append(f'{identity}: {url}/tree/{revision}')
    destination = licenses / identity
    files = subprocess.check_output(['git', '-C', str(checkout), 'ls-files', '-z'], text=True).split('\0')
    notices = [name for name in files if name and pathlib.Path(name).name.upper().startswith(('LICENSE', 'LICENCE', 'NOTICE', 'COPYING', 'AUTHORS'))]
    if not notices:
        raise SystemExit(f'{identity}: no license or notice files found')
    for name in notices:
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(checkout / name, target)
(licenses / 'Swift-Package-Sources.txt').write_text('\n'.join(index) + '\n')
PY
# Hardening (Documentation/APP_HARDENING.md): strip before signing so the code signature covers the stripped file.
# strip -x keeps the 6 undefined imports (libSystem symbols the loader needs); everything else goes.
if [[ -n "$sign_id" && "$sign_id" != "-" ]]; then
    strip -x "$app/Contents/MacOS/MacXT"
    codesign --force --options runtime --timestamp --sign "$sign_id" "$app/Contents/MacOS/nextufs"
    codesign --force --options runtime --timestamp --sign "$sign_id" --entitlements Bundle/Entitlements.plist "$app"
else
    strip -x "$app/Contents/MacOS/MacXT"
    codesign --force --sign - "$app/Contents/MacOS/nextufs"
    codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
# The app embeds no dylib and loads none at run time, so Library Validation stays on: nothing may ask
# the kernel for a page of memory that is both writable and executable, except the one MAP_JIT region
# that --jit compiles 68040 code into (com.apple.security.cs.allow-jit: written with pthread write
# protection switched per thread, never writable and executable at once). Only an entitlement switched
# on weakens the runtime; the same keys written as false are the hardened default and pass.
[[ "$(codesign -d --entitlements :- "$app" 2>/dev/null | tr -d ' \t\n' | grep -cE '<key>(com\.apple\.security\.cs\.)?(allow-unsigned-executable-memory|disable-library-validation|disable-executable-page-protection)</key><true/>')" == 0 ]] || {
    echo "The signature carries an entitlement that weakens the Hardened Runtime." >&2
    exit 1
}
echo "Exported symbols left in the release binary: $(nm -gU "$app/Contents/MacOS/MacXT" 2>/dev/null | wc -l | tr -d ' ')"
architectures="$(lipo -archs "$app/Contents/MacOS/MacXT")"
[[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]] || {
    echo "Release binary is not Universal: $architectures" >&2
    exit 1
}
echo "Built $app"

if [[ "$release" == "--release" ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
    archive=".build/MacXT-${version}-universal.zip"
    rm -f "$archive"
    ditto -c -k --keepParent "$app" "$archive"
    xcrun notarytool submit "$archive" --keychain-profile "${NOTARY_PROFILE:-App Store Connect Profile}" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --verbose=2 --type execute "$app"
    rm -f "$archive"
    ditto -c -k --keepParent "$app" "$archive"
    (cd .build && shasum -a 256 "${archive:t}" > SHA256SUMS.txt)
    echo "Notarized and stapled: $archive"
fi
