#!/usr/bin/env python3
"""Reproduce the clipboard login wrapper's shutdown regression on disposable SSD clones.

Usage: python3 Guest/SharedClipboard/test_shutdown.py DISK ROM [--binary MacXT]
The source disk is never booted or modified. It must not be open in an emulator.
Requires macOS APFS cloning and the project's built nextufs helper and MacXT.
"""
import argparse
import ast
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("disk", type=Path)
    parser.add_argument("rom", type=Path)
    parser.add_argument("--binary", type=Path, default=ROOT / ".build/release/MacXT")
    args = parser.parse_args()
    disk = args.disk.resolve()
    opened = subprocess.run(["/usr/sbin/lsof", str(disk)], capture_output=True, text=True)
    if opened.returncode != 1 or opened.stdout or opened.stderr:
        raise SystemExit("Source disk may be open; stop its emulator before testing.")
    ufs = ROOT / ".build/first-aid/nextufs"
    source = Path(__file__).with_name("SharedClipboard.m").read_text()
    block = source.split("static int writeScript(void)", 1)[1].split("static void startServing", 1)[0]
    quoted = block.split("fprintf(file,", 1)[1].split(", program, WORKSPACE)", 1)[0]
    generated = "".join(ast.literal_eval(s) for s in re.findall(r'"(?:\\.|[^"\\])*"', quoted))
    fixed = generated % ("/me/.MacXTClipboard/clipboard", "/usr/lib/NextStep/Workspace.app/Workspace")
    assert "trap '' 1\n" in fixed, "Generated login script no longer protects Workspace from SIGHUP"
    baseline = fixed.replace("trap '' 1\n", "")
    work = Path(tempfile.mkdtemp(prefix="macxt-shutdown-regression."))
    print(f"Test artifacts: {work}", flush=True)
    script = work / "power.script"
    script.write_text("wait 120000\npower\nwait 2000\nkey 2a\nwait 60000\n")
    for label, wrapper, expected in [("baseline", baseline, "ts 1 cd 0 rc 0"),
                                     ("fixed", fixed, "ts 0 cd 0 rc 42")]:
        clone = work / (label + ".img")
        subprocess.run(["cp", "-c", str(disk), str(clone)], check=True)
        subprocess.run([str(ufs), "mkfile", "--overwrite", str(clone),
                        "/me/.MacXTClipboard/login", wrapper], check=True)
        before = subprocess.check_output([str(ufs), "browse", "--raw", str(clone),
                                          "/private/adm/messages"])
        command = [str(args.binary.resolve()), "--windowless", "--rom", str(args.rom.resolve()),
                   "--turbo", "--color", "--startup", "ssd", "--pv-disk", str(clone),
                   "--no-cd-drive", "--script", str(script)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=180)
        (work / (label + ".log")).write_text(result.stdout + result.stderr)
        result.check_returncode()
        after = subprocess.check_output([str(ufs), "browse", "--raw", str(clone),
                                         "/private/adm/messages"])
        assert after.startswith(before), "Guest log rotated; inspect test artifacts"
        messages = after[len(before):].decode(errors="replace")
        (work / (label + ".messages")).write_text(messages)
        assert expected in messages, f"{label}: missing expected Workspace status; see {work}"
        if label == "baseline":
            assert "The guest switched the machine off." not in result.stdout
            assert messages.count("logged in") >= 2, "Baseline did not reproduce the login loop"
        else:
            assert "The guest switched the machine off." in result.stdout
            assert messages.count("logged in") == 1, "Fixed guest unexpectedly logged in again"
        print(f"PASS {label}: {expected}", flush=True)
    print("PASS: original wrapper relogs in; generated fixed wrapper powers off.")


if __name__ == "__main__":
    main()
