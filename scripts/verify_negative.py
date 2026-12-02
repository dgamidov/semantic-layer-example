import argparse
import json
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def expect_rejection(marker: str, *args: str | Path) -> None:
    result = subprocess.run(
        [ROOT / ".lake/build/bin/finance", *args], capture_output=True, text=True, cwd=ROOT
    )
    if result.returncode != 1 or marker not in result.stderr:
        raise RuntimeError(f"Expected {marker!r}, got {result.returncode}\n{result.stderr}")
    print(f"Rejected as expected: {marker}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Exercise the Lean gates with corrupted copies")
    parser.add_argument("run", nargs="?", type=Path, default=ROOT / "out/current")
    run = parser.parse_args().run.resolve(strict=True)
    subprocess.run(["lake", "build", "finance"], cwd=ROOT, check=True)
    with TemporaryDirectory(prefix="finance-negative-") as temp:
        temp = Path(temp)
        sql = temp / "sql"
        shutil.copytree(run / "sql", sql)
        balance = sql / "02_trial_balance.sql"
        original = balance.read_text(encoding="utf-8")
        bad = original.replace("(opening_minor + net_minor)", "(opening_minor - net_minor)")
        if bad == original:
            raise RuntimeError("The closing-balance expression changed; update the negative test")
        balance.write_text(bad, encoding="utf-8")
        expect_rejection("SQL drift", "verify-sql", sql)

        snapshot = json.loads((run / "verification.json").read_text(encoding="utf-8"))
        event_id = snapshot["postings"][0]["event_id"]
        debit, credit = sorted(
            (row for row in snapshot["postings"] if row["event_id"] == event_id),
            key=lambda row: row["entry_no"],
        )[:2]
        debit["debit_minor"] += 1
        credit["credit_minor"] += 1
        corrupt = temp / "verification.json"
        corrupt.write_text(json.dumps(snapshot), encoding="utf-8")
        expect_rejection("L1 postings: row mismatch", "verify-data", run / "events.jsonl", corrupt)


if __name__ == "__main__":
    main()
