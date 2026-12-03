"""CLI regression checks using temporary synthetic ROMs; no external assets needed."""
from pathlib import Path
import subprocess
import tempfile


binary = Path(__file__).resolve().parents[1] / ".build/debug/MacXT"


def check(rom, model, extra, code, expected, trace_count=None):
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
    else:
        assert not traces, result.stdout


with tempfile.TemporaryDirectory(prefix="macxt-probe-") as directory:
    root = Path(directory)
    for name, program in {
        "stop": bytes.fromhex("4e72 2700"),
        "loop": bytes.fromhex("60fe"),
        "fault": bytes.fromhex("1039 03000000"),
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
    for invalid in ["0", "-1", "10000001", "abc", "999999999999999999999999"]:
        check(root / "stop", "68030", ["--probe-limit", invalid], 1,
              ["--probe-limit must be an integer"])
    check(root / "stop", "68030", ["--probe-limit"], 1,
          ["--probe-limit must be an integer"])
    check(root / "missing", "68030", [], 1, ["ROM load failed"])
    check(root / "loop", "68030", [], 3, ["100000 instructions"], 16)

print("Passed 24 CLI checks: four CPUs, STOP/cap/fault, trace bounds, limits and load failure.")