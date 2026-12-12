#!/usr/bin/env python3
"""Restore known DarkForest ATC frame lengths in a NEW copy of a stopped guest disk."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct


# Only these exact original resources have been investigated. No heuristic edits.
RESOURCES = {
    "Done.snd": ("727ebb84828645d02281c19225b822e789e6a6a4e9e63b2797ce46e088c46d7d", 17, (2050, 82, 66)),
    "Forest.snd": ("8eb87d0c0583a33f1d2e0e37a6f4ddbb8776152453066fcf59c3f8179588bbc3", 672, (81688, 80, 66)),
    "RipButton.snd": ("04d8d80a328651066a45e2692d8020d2244e324662b9919e7513ef9e02055599", 214, None),
}
APP = "/NextDeveloper/Demos/DarkForest.app/"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def frame_lengths(data):
    """Return every frame's header edit and any incomplete final frame.

    ATC: 2 header bytes, 20 packed exponent bytes, 32 presence bytes,
    then one 4-bit mantissa per set presence bit, rounded to 16-bit words.
    This is metadata reconstruction, not an audio decoder.

    A final frame with fewer bytes than its presence bits call for still gets
    its full length: left at zero, it made the DSP decoder end Done.snd and
    Forest.snd with a full-scale burst. Its last mantissas are not in the
    file; what the decoder receives in their place was not traced.
    """
    require(len(data) >= 48, "short sound header")
    magic, start, size, fmt, rate, channels = struct.unpack_from(">6I", data)
    require((magic, start, fmt, rate, channels) == (0x2E736E64, 28, 19, 22050, 1),
            "unsupported sound header")
    require(start + size == len(data), "sound size mismatch")
    samples, method, dropped, encoded, reserved = struct.unpack_from(">5I", data, start)
    require(samples > 0 and samples % 2 == 0 and (method, dropped, encoded, reserved) == (2, 0, 1024, 0),
            "unsupported compression header")
    edits = []
    pos = start + 20
    while pos < len(data):
        require(pos + 2 <= len(data), "short frame header")
        length, exponent = data[pos:pos + 2]
        require(length == 0 and exponent <= 16, "unexpected frame header")
        if exponent == 16:
            count = 2
        else:
            require(pos + 54 <= len(data), "short presence vector")
            mantissas = sum(byte.bit_count() for byte in data[pos + 22:pos + 54])
            count = 54 + 2 * ((mantissas + 3) // 4)
        edits.append((pos, count))
        if pos + count > len(data):
            return edits, (pos, count, len(data) - pos)
        pos += count
    return edits, None


def repair_resource(name, data):
    digest, frames, expected_tail = RESOURCES[name]
    require(hashlib.sha256(data).hexdigest() == digest, name + ": unrecognized resource; refusing repair")
    edits, tail = frame_lengths(data)
    require(len(edits) == frames + (tail is not None) and tail == expected_tail, name + ": frame validation failed")
    return edits, {"name": name, "original_sha256": digest, "complete_frames": frames,
                   "incomplete_tail_offset_needed_available": tail}


class Disk:
    """Read-only big-endian UFS1 reader for the verified NeXT disk layout."""
    partition = 163840

    def __init__(self, stream):
        self.stream = stream
        stream.seek(0, 2)
        self.size = stream.tell()
        sb = self.read(self.partition + 8192, 1380)
        word = lambda offset: struct.unpack_from(">I", sb, offset)[0]
        require(word(1372) == 0x11954, "unsupported filesystem magic")
        self.iblkno, self.cgoffset, self.cgmask = word(16), word(24), word(28)
        self.bsize, self.fsize, self.nindir = word(48), word(52), word(116)
        self.ipg, self.fpg = word(184), word(188)
        require((self.bsize, self.fsize, self.nindir) == (8192, 1024, 2048), "unsupported UFS geometry")
        require(self.ipg > 0 and self.fpg > 0, "invalid UFS inode geometry")

    def read(self, offset, count):
        require(0 <= offset <= self.size and 0 <= count <= self.size - offset, "read outside disk")
        self.stream.seek(offset)
        data = self.stream.read(count)
        require(len(data) == count, "short disk read")
        return data

    def inode(self, number):
        group = number // self.ipg
        start = self.fpg * group + self.cgoffset * (group & ~self.cgmask & 0xFFFFFFFF)
        offset = self.partition + (start + self.iblkno) * self.fsize + number % self.ipg * 128
        inode = self.read(offset, 128)
        mode = struct.unpack_from(">H", inode)[0]
        size = struct.unpack_from(">Q", inode, 8)[0]
        require(size <= 16 * 1024 * 1024, "unexpectedly large directory/resource")
        count = (size + self.bsize - 1) // self.bsize
        blocks = list(struct.unpack_from(">12I", inode, 40)[:count])
        if count > 12:
            indirect = struct.unpack_from(">I", inode, 88)[0]
            require(indirect != 0 and count <= 12 + self.nindir, "unsupported indirect blocks")
            blocks.extend(struct.unpack(">2048I", self.read(self.partition + indirect * self.fsize, self.bsize))[:count - 12])
        require(all(blocks), "sparse resource/directory")
        return mode, size, blocks

    def contents(self, number):
        mode, size, blocks = self.inode(number)
        data = b"".join(self.read(self.partition + block * self.fsize, min(self.bsize, size - i * self.bsize))
                        for i, block in enumerate(blocks))
        return mode, data, blocks

    def lookup(self, path):
        number = 2
        for component in path.strip("/").split("/"):
            mode, data, _ = self.contents(number)
            require(mode & 0o170000 == 0o040000, "path component is not a directory")
            pos, found = 0, None
            while pos < len(data):
                require(pos + 8 <= len(data), "short directory entry")
                child, length, namesize = struct.unpack_from(">IHH", data, pos)
                require(length >= 8 and pos + length <= len(data) and namesize <= length - 8,
                        "invalid directory entry")
                if child and data[pos + 8:pos + 8 + namesize] == component.encode("ascii"):
                    found = child
                    break
                pos += length
            require(found is not None, "missing guest path: " + path)
            number = found
        return number


def disk_patches(disk):
    patches, reports = {}, []
    for name in RESOURCES:
        mode, data, blocks = disk.contents(disk.lookup(APP + name))
        require(mode & 0o170000 == 0o100000, "resource is not a regular file")
        edits, report = repair_resource(name, data)
        for offset, value in edits:
            absolute = disk.partition + blocks[offset // disk.bsize] * disk.fsize + offset % disk.bsize
            require(absolute not in patches and disk.read(absolute, 1) == b"\0", "overlapping or unexpected header")
            patches[absolute] = value
        reports.append(report)
    return patches, reports


def repair_disk(source, destination):
    source, destination = Path(source), Path(destination)
    require(source.resolve() != destination.resolve(), "source and destination must differ")
    with source.open("rb") as original:
        disk = Disk(original)
        patches, reports = disk_patches(disk)
        # Exclusive creation: never overwrite a disk or an existing backup.
        with destination.open("xb+") as output:
            try:
                original.seek(0)
                shutil.copyfileobj(original, output)
                output.flush()
                copied_patches, _ = disk_patches(Disk(output))
                require(copied_patches == patches, "source changed while copying")
                for offset, value in patches.items():
                    output.seek(offset)
                    output.write(bytes([value]))
                output.flush()
                # Verify the entire output, not just resource headers.
                original.seek(0)
                output.seek(0)
                offset = 0
                while offset < disk.size:
                    expected = bytearray(original.read(min(1024 * 1024, disk.size - offset)))
                    require(expected, "source changed while verifying")
                    for address, value in patches.items():
                        if offset <= address < offset + len(expected):
                            expected[address - offset] = value
                    require(output.read(len(expected)) == expected, "output verification failed")
                    offset += len(expected)
                require(not original.read(1) and not output.read(1), "disk size changed")
            except BaseException:
                destination.unlink()
                raise
    return {"output": str(destination), "changed_header_bytes": len(patches), "resources": reports}


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog="Stop the guest first. The source disk remains untouched; the bytes missing from an incomplete final frame cannot be reconstructed.")
    parser.add_argument("source", type=Path, help="stopped NeXT UFS guest disk")
    parser.add_argument("destination", type=Path, help="new disk path (must not exist)")
    args = parser.parse_args()
    try:
        print(json.dumps(repair_disk(args.source, args.destination), indent=2))
    except (OSError, ValueError) as error:
        parser.exit(1, str(error) + "\n")


if __name__ == "__main__":
    main()
