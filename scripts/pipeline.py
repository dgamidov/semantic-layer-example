import argparse
import json
import os
import shutil
import subprocess
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory, mkdtemp

from pyspark.sql import SparkSession
from pyspark.sql import functions as F

from events import generate

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "out"
EVENT_SCHEMA = "event_id STRING, day DATE, product STRING, kind STRING, quantity BIGINT"
TABLES = {
    "postings": ("l1/postings", "01_postings.sql"),
    "trial_balance": ("l2/trial_balance", "02_trial_balance.sql"),
    "daily_pnl": ("l3/daily_pnl", "03_daily_pnl.sql"),
    "monthly_product_pnl": ("l3/monthly_product_pnl", "05_monthly_product_pnl.sql"),
    "monthly_company_pnl": ("l3/monthly_company_pnl", "06_monthly_company_pnl.sql"),
}
SEMANTIC_QUERIES = {
    "monthly_product_metrics": "05_monthly_product_pnl.sql",
    "monthly_company_metrics": "06_monthly_company_pnl.sql",
}


def lean(*args: str | Path) -> None:
    subprocess.run([ROOT / ".lake/build/bin/finance", *args], cwd=ROOT, check=True)


@contextmanager
def spark_session():
    with TemporaryDirectory(prefix="finance-warehouse-") as warehouse:
        spark = (
            SparkSession.builder.appName("Verified finance marts")
            .master("local[2]")
            .config("spark.ui.enabled", "false")
            .config("spark.ui.showConsoleProgress", "false")
            .config("spark.sql.session.timeZone", "UTC")
            .config("spark.sql.ansi.enabled", "true")
            .config("spark.sql.shuffle.partitions", "2")
            .config("spark.sql.warehouse.dir", Path(warehouse).as_uri())
            .getOrCreate()
        )
        try:
            yield spark
        finally:
            spark.stop()


def sql(run: Path, filename: str) -> str:
    return (run / "sql" / filename).read_text(encoding="utf-8")


def register_semantic_layer(spark: SparkSession, run: Path) -> None:
    daily = (run / TABLES["daily_pnl"][0]).as_uri()
    spark.sql(f"CREATE TABLE spark_catalog.default.daily_pnl USING PARQUET LOCATION '{daily}'")
    spark.sql(sql(run, "04_finance_metrics.sql"))


def materialize(spark: SparkSession, run: Path, name: str):
    location, query = TABLES[name]
    target = run / location
    spark.sql(sql(run, query)).write.parquet(str(target))
    return spark.read.parquet(str(target))


def build_tables(spark: SparkSession, run: Path) -> None:
    (
        spark.read.schema(EVENT_SCHEMA)
        .option("mode", "FAILFAST")
        .json(str(run / "events.jsonl"))
        .createOrReplaceTempView("events")
    )
    for name in ("postings", "trial_balance"):
        materialize(spark, run, name).createOrReplaceTempView(name)
    materialize(spark, run, "daily_pnl")
    register_semantic_layer(spark, run)
    for name in ("monthly_product_pnl", "monthly_company_pnl"):
        materialize(spark, run, name)


def export_snapshot(spark: SparkSession, run: Path, destination: Path) -> None:
    # Re-read the stored Parquet. Re-query the metric view with both grouping sets.
    frames = {name: spark.read.parquet(str(run / location)) for name, (location, _) in TABLES.items()}
    frames.update({name: spark.sql(sql(run, query)) for name, query in SEMANTIC_QUERIES.items()})
    snapshot = {}
    for name, frame in frames.items():
        rows = frame.select(
            F.to_json(F.struct("*"), options={"ignoreNullFields": "false"}).alias("json")
        ).collect()
        snapshot[name] = [json.loads(row) for row in sorted(item.json for item in rows)]
    destination.write_text(json.dumps(snapshot, ensure_ascii=False), encoding="utf-8")


def publish(run: Path) -> None:
    link = OUT / f".current-{run.name}"
    link.symlink_to(run.relative_to(OUT), target_is_directory=True)
    try:
        link.replace(OUT / "current")
    finally:
        link.unlink(missing_ok=True)


def build(source: Path | None) -> None:
    runs = OUT / "runs"
    runs.mkdir(parents=True, exist_ok=True)
    run = Path(mkdtemp(prefix="run-", dir=runs))
    print(f"Building {run}", flush=True)
    shutil.copytree(ROOT / "sql", run / "sql")
    lean("verify-sql", run / "sql")
    events = run / "events.jsonl"
    if source is None:
        generate(events)
    else:
        shutil.copyfile(source, events)
    lean("verify-events", events)
    snapshot = run / "verification.json"
    with spark_session() as spark:
        build_tables(spark, run)
        export_snapshot(spark, run, snapshot)
    lean("verify-data", events, snapshot)
    publish(run)
    print(f"Published {run} as {OUT / 'current'}")


def verify_existing(run: Path) -> None:
    lean("verify-sql", run / "sql")
    with TemporaryDirectory(prefix="finance-verification-") as temp:
        snapshot = Path(temp) / "verification.json"
        with spark_session() as spark:
            register_semantic_layer(spark, run)
            export_snapshot(spark, run, snapshot)
        lean("verify-data", run / "events.jsonl", snapshot)


def report(run: Path) -> None:
    lean("verify-sql", run / "sql")
    with spark_session() as spark:
        register_semantic_layer(spark, run)
        spark.sql(sql(run, "05_monthly_product_pnl.sql")).orderBy("period", "product").show(
            truncate=False
        )
        spark.sql(sql(run, "06_monthly_company_pnl.sql")).orderBy("period").drop("product").show(
            truncate=False
        )


def main() -> None:
    parser = argparse.ArgumentParser(description="Spark reporting marts with a Lean gate")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("build").add_argument("events", nargs="?", type=Path)
    for command in ("verify-data", "report"):
        commands.add_parser(command).add_argument(
            "run", nargs="?", type=Path, default=OUT / "current"
        )
    args = parser.parse_args()
    subprocess.run(["lake", "build", "finance"], cwd=ROOT, check=True)
    if args.command == "build":
        build(args.events)
    elif args.command == "verify-data":
        verify_existing(args.run.resolve(strict=True))
    else:
        report(args.run.resolve(strict=True))


if __name__ == "__main__":
    main()
