import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    "repair_graphical_boot", Path(__file__).with_name("repair-graphical-boot.py"))
repair = importlib.util.module_from_spec(spec)
spec.loader.exec_module(repair)


class GraphicalBootRepairTests(unittest.TestCase):
    def test_shorthand_preserves_text_and_escapes(self):
        source = b'/* startup */\n"Checking*Disk...";\n"Say \\"hello\\"";\n'
        expected = (b'/* startup */\n"Checking*Disk..." = "Checking*Disk...";\n'
                    b'"Say \\"hello\\"" = "Say \\"hello\\"";\n')
        self.assertEqual(repair.explicit_values(source), (expected, 2))
        self.assertEqual(repair.explicit_values(expected), (expected, 0))

    def test_explicit_localization_and_comments_are_unchanged(self):
        source = b'/* "comment"; */\n"key" = "translated value";\n\n'
        self.assertEqual(repair.explicit_values(source), (source, 0))

    def test_crlf_and_non_ascii_are_preserved(self):
        source = b'  "caf\xe9";\r\n'
        self.assertEqual(repair.explicit_values(source),
                         (b'  "caf\xe9" = "caf\xe9";\r\n', 1))

    def test_existing_destination_is_not_overwritten(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "source.img"
            target = Path(folder) / "target.img"
            source.write_bytes(b"original")
            target.write_bytes(b"existing")
            with self.assertRaises(ValueError):
                repair.repair(source, target, Path(__file__))
            self.assertEqual(source.read_bytes(), b"original")
            self.assertEqual(target.read_bytes(), b"existing")


if __name__ == "__main__":
    unittest.main()
