#!/usr/bin/env python3
"""Repair OPENSTEP graphical-boot resources on a new disk copy, never the source."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

RESOURCE = "/usr/lib/NextStep/Resources/English.lproj/Bootstrap.strings"
ENTRY = re.compile(r'^(\s*)("(?:[^"\\\r\n]|\\.)*")(\s*;\s*)$')


def explicit_values(data):
    """Avoid the guest NXStringTable shorthand path that calls strcpy(NULL, key)."""
    text = data.decode("latin1")
    output = []
    count = 0
    for line in text.splitlines(keepends=True):
        match = ENTRY.fullmatch(line)
        if match:
            prefix, key, suffix = match.groups()
            output.append(f"{prefix}{key} = {key}{suffix}")
            count += 1
        else:
            output.append(line)
    return "".join(output).encode("latin1"), count


def repair(source, destination, helper):
    source = source.resolve(strict=True)
    destination = destination.absolute()
    helper = helper.resolve(strict=True)
    if not source.is_file() or destination.exists() or source == destination:
        raise ValueError("Use a regular source image and a new, nonexistent destination.")
    if not os.access(helper, os.X_OK):
        raise ValueError("The nextufs helper is not executable; run Bundle/build-first-aid.sh.")
    before = source.stat()
    with tempfile.TemporaryDirectory(prefix=".graphical-boot-", dir=destination.parent) as work:
        image = Path(work) / "disk.img"
        log = Path(work) / "repair.log"
        # APFS clone when available; otherwise make an ordinary independent copy.
        copied = subprocess.run(["/bin/cp", "-c", str(source), str(image)],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if copied.returncode:
            shutil.copyfile(source, image)
        with log.open("wb") as output:
            def run(*args):
                output.write(("nextufs " + " ".join(map(str, args)) + "\n").encode())
                output.flush()
                result = subprocess.run([str(helper), *map(str, args)],
                                        stdout=output, stderr=subprocess.STDOUT, timeout=120)
                return result.returncode

            data = subprocess.run([str(helper), "browse", "--raw", str(image), RESOURCE],
                                  capture_output=True, check=True, timeout=120).stdout
            fixed, count = explicit_values(data)
            if count:
                if run("mkfile", "--overwrite", image, RESOURCE, fixed.decode("latin1")):
                    raise RuntimeError("Resource update failed; the source was not changed.")
                actual = subprocess.run([str(helper), "browse", "--raw", str(image), RESOURCE],
                                        capture_output=True, check=True, timeout=120).stdout
                if actual != fixed:
                    raise RuntimeError("Resource readback did not match; the source was not changed.")
            # A clean flag alone does not establish consistency. Always run every phase.
            for _ in range(3):
                if run("fsck", "-n", image) == 0:
                    break
                if run("fsck", "-y", image) not in (0, 1, 2):
                    raise RuntimeError("Filesystem repair failed; the source was not changed.")
            else:
                raise RuntimeError("Filesystem still needs repair; the source was not changed.")
        after = source.stat()
        if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
                after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns):
            raise RuntimeError("Source changed during copying. Stop the emulator and retry.")
        # Exclusive creation prevents replacing an image created while the repair ran.
        with image.open("rb") as inp, destination.open("xb") as out:
            shutil.copyfileobj(inp, out, 8 * 1024 * 1024)
            out.flush()
            os.fsync(out.fileno())
        with Path(str(destination) + ".graphical-boot-repair.log").open("xb") as out:
            out.write(log.read_bytes())
    print(f"Repaired copy: {destination}")
    print(f"Expanded {count} shorthand entries; filesystem check passed.")
    print(f"Original retained: {source}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Stopped OPENSTEP hard disk or SSD image")
    parser.add_argument("destination", type=Path, help="New repaired image path (must not exist)")
    parser.add_argument("--helper", type=Path,
                        default=Path(__file__).resolve().parents[1] / ".build/first-aid/nextufs")
    args = parser.parse_args()
    repair(args.source, args.destination, args.helper)


if __name__ == "__main__":
    main()
