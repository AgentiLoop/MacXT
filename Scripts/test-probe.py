"""CLI regression checks using temporary synthetic ROMs; no external assets needed."""
from pathlib import Path
import re
import subprocess
import tempfile


binary = Path(__file__).resolve().parents[1] / ".build/debug/MacXT"
checks = 0


def check(rom, model, extra, code, expected, trace_count=None):
    global checks
    result = subprocess.run(
        [str(binary), "--probe-rom", str(rom), "--cpu", model, *extra],
        capture_output=True, text=True, timeout=30,
    )
    assert result.returncode == code, (result.returncode, result.stdout, result.stderr)
    for text in expected:
        assert text in result.stdout, (text, result.stdout)
    traces = [line for line in result.stdout.splitlines()
              if line.startswith("Last attempted instruction PCs: ")]
    if trace_count is not None:
        assert len(traces) == 1, result.stdout
        assert len(traces[0].split(": ")[1].split()) == trace_count, result.stdout
        for prefix in ["D", "A"]:
            registers = re.findall(rf"\b{prefix}([0-7])=\$([0-9A-F]{{8}})\b", result.stdout)
            assert [int(index) for index, value in registers] == list(range(8)), result.stdout
        assert len(re.findall(r"\bSR=\$[0-9A-F]{4}\b", result.stdout)) == 1, result.stdout
    else:
        assert not traces, result.stdout
    checks += 1


with tempfile.TemporaryDirectory(prefix="macxt-probe-") as directory:
    root = Path(directory)
    for name, program in {
        "stop": bytes.fromhex("4e72 2700"),
        "loop": bytes.fromhex("60fe"),
        "fault": bytes.fromhex("1039 03000000"),
        "registers": bytes.fromhex("203c 89abcdef 227c 04001234 4e72 271f"),
    }.items():
        rom = bytearray(64 * 1024)
        rom[:8] = bytes.fromhex("04010000 00000100")
        rom[0x100:0x100 + len(program)] = program
        (root / name).write_bytes(rom)
    for model in ["68000", "68020", "68030", "68040"]:
        check(root / "stop", model, [], 0,
              ["CPU stopped (not proof of boot)", "1 instructions", "PC=$00000104"], 1)
        check(root / "loop", model, ["--probe-limit", "20"], 3,
              ["instruction limit reached (incomplete)", "20 instructions", "PC=$00000100"], 16)
        check(root / "loop", model, ["--probe-limit", "1"], 3,
              ["1 instructions", "PC=$00000100"], 1)
        check(root / "fault", model, [], 2,
              ["Probe halted after 0 instructions", "Unimplemented read at $03000000"], 1)
        check(root / "registers", model, ["--probe-limit", "100000000"], 0,
              ["3 instructions", "D0=$89ABCDEF", "A1=$04001234", "A7=$04010000", "SR=$271F"], 3)
    for invalid in ["0", "-1", "100000001", "abc", "999999999999999999999999"]:
        check(root / "stop", "68030", ["--probe-limit", invalid], 1,
              ["--probe-limit must be an integer"])
    check(root / "stop", "68030", ["--probe-limit"], 1,
          ["--probe-limit must be an integer"])
    check(root / "missing", "68030", [], 1, ["ROM load failed"])
    check(root / "loop", "68030", [], 3, ["100000 instructions"], 16)

    # Guest TUR selection must reach the attached target, not just parse its path.
    program = bytearray()
    for register, value in [(8, 7), (4, 0), (2, 0x80), *[(2, 0)] * 6, (3, 0x42)]:
        program += bytes.fromhex("13fc") + value.to_bytes(2, "big")
        program += (0x02014000 + register).to_bytes(4, "big")
    program += bytes.fromhex("7000 1039 02014006 4e72 2700")
    rom = bytearray(64 * 1024)
    rom[:8] = bytes.fromhex("04010000 00000100")
    rom[0x100:0x100 + len(program)] = program
    (root / "select").write_bytes(rom)
    image = root / "image with spaces.iso"
    image.write_bytes(bytes(range(256)) * 8)
    original = image.read_bytes()
    for model in ["68000", "68020", "68030", "68040"]:
        for option, description in [("--scsi-disk", "disk, 4 blocks of 512 bytes"),
                                    ("--scsi-cdrom", "CD-ROM, 1 blocks of 2048 bytes")]:
            check(root / "select", model, [option, str(image)], 0,
                  ["Read-only SCSI ID 0: " + description, "D0=$00000004"], 13)
    check(root / "select", "68040", [], 0, ["D0=$00000000"], 13)
    for option in ["--scsi-disk", "--scsi-cdrom"]:
        check(root / "stop", "68040", [option], 1, ["requires an image path"])
        check(root / "stop", "68040", [option, "--probe-limit", "1"], 1, ["requires an image path"])
        check(root / "stop", "68040", [option, str(root / "absent")], 1, ["SCSI image load failed"])
        check(root / "stop", "68040", [option, str(image), option, str(image)], 1, ["Specify only one"])
    check(root / "stop", "68040", ["--scsi-disk", str(image), "--scsi-cdrom", str(image)],
          1, ["Specify only one"])
    for size in [0, 513]:
        invalid = root / "invalid-image"
        invalid.write_bytes(bytes(size))
        for option in ["--scsi-disk", "--scsi-cdrom"]:
            check(root / "stop", "68040", [option, str(invalid)], 1, ["SCSI image load failed"])
    assert image.read_bytes() == original, "Probe modified the attached image"

print(f"Passed {checks} CLI checks: CPUs, execution limits, traces, read-only media attachment and invalid options.")