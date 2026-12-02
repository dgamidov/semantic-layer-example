import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
EXAMPLES = ROOT / "examples/external_query"


def main() -> None:
    weighted = (EXAMPLES / "weighted_margin.sql").read_text(encoding="utf-8").strip().removesuffix(";")
    average = (EXAMPLES / "average_margin.sql").read_text(encoding="utf-8")
    baseline = f"WITH baseline AS (\n{weighted}\n)\n"
    columns = "MONTHLY_MARGIN_COLUMNS"
    grain = "MONTHLY_MARGIN_GRAIN"
    rate = "MONTHLY_MARGIN_RATE"

    cases = [
        ("weighted-margin", weighted, None, ("Lean verified 4 monthly company",)),
        ("missing-column", baseline + "SELECT period FROM baseline", columns, ()),
        ("extra-column", baseline + "SELECT *, 1 AS extra FROM baseline", columns, ()),
        ("duplicate-column", baseline + "SELECT *, gross_margin_bps FROM baseline", columns, ()),
        (
            "text-rate",
            baseline + "SELECT period, CAST(gross_margin_bps AS STRING) AS gross_margin_bps FROM baseline",
            columns,
            ("observed",),
        ),
        (
            "fractional-rate",
            baseline + "SELECT period, gross_margin_bps + 0.5 AS gross_margin_bps FROM baseline",
            columns,
            ("observed",),
        ),
        (
            "null-period",
            baseline
            + """SELECT CASE WHEN period = '2026-01' THEN NULL ELSE period END AS period,
                        gross_margin_bps FROM baseline""",
            columns,
            ('"period":null',),
        ),
        ("missing-month", baseline + "SELECT * FROM baseline WHERE period <> '2026-02'", grain, ()),
        (
            "duplicate-month",
            baseline + "SELECT * FROM baseline UNION ALL SELECT * FROM baseline WHERE period = '2026-01'",
            grain,
            (),
        ),
        (
            "unexpected-month",
            baseline + "SELECT * FROM baseline UNION ALL SELECT '2026-05', 1400L",
            grain,
            (),
        ),
        (
            "wrong-month-format",
            baseline + "SELECT replace(period, '-', '/') AS period, gross_margin_bps FROM baseline",
            grain,
            ("2026/01",),
        ),
        ("average-of-percentages", average, rate, ('"gross_margin_bps":1400', '"gross_margin_bps":3000')),
        (
            "null-with-positive-revenue",
            baseline
            + """SELECT period, CASE WHEN period = '2026-01' THEN NULL ELSE gross_margin_bps END
                        AS gross_margin_bps FROM baseline""",
            rate,
            ('"gross_margin_bps":null,"period":"2026-01"',),
        ),
        (
            "value-with-zero-revenue",
            baseline
            + """SELECT period, CASE WHEN period = '2026-02' THEN 0L ELSE gross_margin_bps END
                        AS gross_margin_bps FROM baseline""",
            rate,
            ('"gross_margin_bps":null,"period":"2026-02"', '"gross_margin_bps":0,"period":"2026-02"'),
        ),
        (
            "value-with-negative-revenue",
            baseline
            + """SELECT period, CASE WHEN period = '2026-03' THEN 10000L ELSE gross_margin_bps END
                        AS gross_margin_bps FROM baseline""",
            rate,
            ('"gross_margin_bps":null,"period":"2026-03"', '"gross_margin_bps":10000,"period":"2026-03"'),
        ),
        (
            "floor-instead-of-truncation",
            """SELECT date_format(period, 'yyyy-MM') AS period,
                      CASE WHEN SUM(revenue_minor) > 0
                        THEN CAST(FLOOR((SUM(revenue_minor) - SUM(cogs_minor)) * 10000L
                                        / SUM(revenue_minor)) AS BIGINT)
                      END AS gross_margin_bps
               FROM daily_pnl
               GROUP BY date_format(period, 'yyyy-MM')""",
            rate,
            ('"gross_margin_bps":-3333', '"gross_margin_bps":-3334'),
        ),
    ]

    with TemporaryDirectory(prefix="finance-query-examples-") as directory:
        for name, statement, rule, details in cases:
            path = Path(directory) / f"{name}.sql"
            path.write_text(statement, encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "scripts/pipeline.py", "verify-query", str(path)],
                cwd=ROOT, capture_output=True, text=True,
            )
            expected_code = 0 if rule is None else 1
            expected = details if rule is None else (f"[{rule}]", *details)
            output = result.stdout + result.stderr
            if result.returncode != expected_code or any(marker not in output for marker in expected):
                raise SystemExit(f"{name}: expected exit {expected_code} and {expected}\n{output}")
            print(f"{name}: {rule or 'accepted'}", flush=True)

    print(f"Checked {len(cases)} external SQL examples")


if __name__ == "__main__":
    main()
