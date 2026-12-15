"""Offline regression for CAPTURE log acceptance, not a database benchmark."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
CHECKER = ROOT / "tool/ci/r612_m84_capture_compare.sh"
ARMS = ("A_original_rls", "B_m83_identity", "C_m84_applied", "D_m84_rollback")
PARITY = "PASS: M612 CAPTURE arms A/B/C/D measured via signed HTTP open_snapshot"
PASS = "PASS: M612 CAPTURE compare successful measurements, exact volumes and 8s budget"


def baseline():
    return [f"Shell: M612_CAPTURE_ARM={arm} round={round_no} outcome=ok elapsed_ms=8000 rows=25013 pages=251"
            for arm in ARMS for round_no in range(1, 4)] + [PARITY]


def changed(old, new):
    rows = baseline()
    assert old in rows[0]
    rows[0] = rows[0].replace(old, new, 1)
    return rows


def main():
    rows = baseline()
    cases = [
        ("exact_limit", rows, True, PASS),
        ("over_limit", changed("8000", "8001"), False, "performance gate failed"),
        ("wrong_rows", changed("25013", "25012"), False, "performance gate failed"),
        ("wrong_pages", changed("pages=251", "pages=250"), False, "performance gate failed"),
        ("failed_measurement", changed("outcome=ok", "outcome=error"), False, "performance gate failed"),
        ("missing_volume", changed(" rows=25013 pages=251", ""), False, "performance gate failed"),
        ("missing_parity", rows[:-1], False, "mandatory parity/cleanup marker missing"),
        ("duplicate", rows + [rows[0]], False, "duplicate measurement"),
        ("missing_round", rows[1:], False, "missing or unexpected measurements"),
        ("unexpected_round", changed("round=1", "round=4"), False, "missing or unexpected measurements"),
        ("unexpected_arm", changed(ARMS[0], "E_extra"), False, "missing or unexpected measurements"),
        ("malformed", changed("elapsed_ms=8000", "elapsed_ms=unknown"), False, "malformed measurement"),
    ]
    with tempfile.TemporaryDirectory(prefix="sct-capture-check-") as tmp:
        log = Path(tmp) / "fixture.log"
        for name, content, expected, message in cases:
            log.write_text("\n".join(content) + "\n", encoding="utf-8")
            result = subprocess.run(["bash", str(CHECKER), str(log)], cwd=ROOT,
                                    capture_output=True, text=True, check=False)
            output = result.stdout + result.stderr
            if (result.returncode == 0) != expected or message not in output or (not expected and PASS in output):
                raise AssertionError(f"{name}: unexpected result {result.returncode}: {output}")
            print(f"PASS: R612_CAPTURE_CHECKER {name}")
    print(f"PASS: R612_CAPTURE_CHECKER {len(cases)}/{len(cases)} offline cases")


if __name__ == "__main__":
    main()
