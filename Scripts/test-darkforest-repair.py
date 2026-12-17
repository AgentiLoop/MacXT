#!/usr/bin/env python3
"""Synthetic regression tests; no copyrighted guest resources required."""
import hashlib
import importlib.util
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("repair", Path(__file__).with_name("repair-darkforest-sound.py"))
repair = importlib.util.module_from_spec(spec)
spec.loader.exec_module(repair)


def sound(payload):
    return struct.pack(">11I", 0x2E736E64, 28, len(payload) + 20, 19, 22050, 1,
                       0, 512, 2, 0, 1024) + bytes(4) + payload


def frame(bits):
    presence = ((1 << bits) - 1).to_bytes(32, "big")
    return bytes(22) + presence + bytes([0x73]) * (2 * ((bits + 3) // 4))


class FrameTests(unittest.TestCase):
    def test_silent_frame(self):
        self.assertEqual(repair.frame_lengths(sound(b"\0\x10")), ([(48, 2)], None))

    def test_every_presence_count(self):
        for bits in range(257):
            with self.subTest(bits=bits):
                data = sound(frame(bits))
                self.assertEqual(repair.frame_lengths(data), ([(48, len(data) - 48)], None))

    def test_multiple_frames(self):
        self.assertEqual(repair.frame_lengths(sound(frame(5) + b"\0\x10" + frame(0))),
                         ([(48, 58), (106, 2), (108, 54)], None))

    def test_truncated_tail_gets_its_full_length(self):
        self.assertEqual(repair.frame_lengths(sound(b"\0\x10" + frame(8)[:-2])),
                         ([(48, 2), (50, 58)], (50, 58, 56)))

    def test_invalid_headers(self):
        valid = sound(frame(1))
        for offset, value in [(0, 0), (7, 24), (11, 0), (15, 3), (23, 2),
                              (35, 1), (48, 56), (49, 17)]:
            with self.subTest(offset=offset):
                data = bytearray(valid)
                data[offset] = value
                with self.assertRaises(ValueError):
                    repair.frame_lengths(data)
        for data in [b"", valid[:47], sound(b"\0"), sound(bytes(4))]:
            with self.assertRaises(ValueError):
                repair.frame_lengths(data)

    def test_unknown_resource_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "unrecognized resource"):
            repair.repair_resource("Done.snd", sound(frame(0)))


class DiskTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.source = Path(self.temp.name) / "source.img"
        self.output = Path(self.temp.name) / "output.img"
        data = sound(frame(5) + b"\0\x10")
        image = bytearray(256 * 1024)
        base = repair.Disk.partition
        for offset, value in {16: 32, 24: 16, 28: 0xFFFFFFFC, 48: 8192, 52: 1024,
                              116: 2048, 184: 192, 188: 1024, 1372: 0x11954}.items():
            struct.pack_into(">I", image, base + 8192 + offset, value)
        for number, mode, size, block in [(2, 0o040755, 512, 40), (3, 0o100444, len(data), 41)]:
            offset = base + 32 * 1024 + number * 128
            struct.pack_into(">H", image, offset, mode)
            struct.pack_into(">Q", image, offset + 8, size)
            struct.pack_into(">I", image, offset + 40, block)
        struct.pack_into(">IHH8s", image, base + 40 * 1024, 3, 512, 8, b"Done.snd")
        self.resource_offset = base + 41 * 1024
        image[self.resource_offset:self.resource_offset + len(data)] = data
        self.original = bytes(image)
        self.source.write_bytes(image)
        resources = {"Done.snd": (hashlib.sha256(data).hexdigest(), 2, None)}
        for name, value in [("APP", "/"), ("RESOURCES", resources)]:
            patcher = patch.object(repair, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_copy_changes_only_frame_lengths(self):
        report = repair.repair_disk(self.source, self.output)
        self.assertEqual(report["changed_header_bytes"], 2)
        result = self.output.read_bytes()
        changed = [(i, byte) for i, byte in enumerate(result) if byte != self.original[i]]
        self.assertEqual(changed, [(self.resource_offset + 48, 58), (self.resource_offset + 106, 2)])
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_same_file_refused(self):
        with self.assertRaises(ValueError):
            repair.repair_disk(self.source, self.source)
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_existing_destination_preserved(self):
        self.output.write_bytes(b"keep this")
        with self.assertRaises(FileExistsError):
            repair.repair_disk(self.source, self.output)
        self.assertEqual(self.output.read_bytes(), b"keep this")

    def test_modified_resource_refused_before_copy(self):
        data = bytearray(self.original)
        data[self.resource_offset + 60] ^= 1
        self.source.write_bytes(data)
        with self.assertRaisesRegex(ValueError, "unrecognized resource"):
            repair.repair_disk(self.source, self.output)
        self.assertFalse(self.output.exists())

    def test_repaired_input_refused(self):
        repair.repair_disk(self.source, self.output)
        with self.assertRaisesRegex(ValueError, "unrecognized resource"):
            repair.repair_disk(self.output, Path(self.temp.name) / "again.img")

    def test_bad_filesystem_refused(self):
        self.source.write_bytes(bytes(len(self.original)))
        with self.assertRaisesRegex(ValueError, "filesystem magic"):
            repair.repair_disk(self.source, self.output)
        self.assertFalse(self.output.exists())

    def test_verification_failure_removes_partial_output(self):
        with patch.object(repair, "disk_patches", side_effect=[({0: 1}, []), ({0: 2}, [])]):
            with self.assertRaisesRegex(ValueError, "source changed"):
                repair.repair_disk(self.source, self.output)
        self.assertFalse(self.output.exists())
        self.assertEqual(self.source.read_bytes(), self.original)


@unittest.skipUnless(os.environ.get("MACXT_DF_ORIGINAL_HD"), "requires original guest assets")
class OriginalAssetsTests(unittest.TestCase):
    def test_all_known_resources(self):
        with open(os.environ["MACXT_DF_ORIGINAL_HD"], "rb") as stream:
            patches, reports = repair.disk_patches(repair.Disk(stream))
        self.assertEqual(len(patches), 905)
        self.assertEqual([r["complete_frames"] for r in reports], [17, 672, 214])


if __name__ == "__main__":
    unittest.main()
