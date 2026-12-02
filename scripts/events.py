import argparse
import json
from pathlib import Path


def generate(path: Path) -> None:
    # Dates are deliberately out of order. February 1 has no events.
    events = [
        ("2026-02-02", "api", "usage", 15),
        ("2026-01-29", "api", "usage", 20),
        ("2026-01-29", "storage", "usage", 7),
        ("2026-01-30", "api", "payment", 1000),
        ("2026-01-30", "api", "overhead", 300),
        ("2026-01-30", "storage", "refund", 2),
        ("2026-01-31", "storage", "overhead", 90),
        ("2026-02-02", "storage", "usage", 10),
        ("2026-02-02", "storage", "refund", 8),
        ("2026-02-03", "api", "refund", 4),
        ("2026-02-03", "storage", "payment", 900),
        ("2026-02-04", "api", "overhead", 450),
        ("2026-02-04", "storage", "overhead", 800),
        ("2026-02-05", "api", "usage", 5),
        ("2026-02-05", "storage", "refund", 2),
        ("2026-02-06", "storage", "usage", 4),
        ("2026-02-06", "api", "payment", 1200),
    ]
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as file:
        for index, (day, product, kind, quantity) in enumerate(events, 1):
            event = dict(
                event_id=f"evt-{index:04}", day=day, product=product, kind=kind, quantity=quantity
            )
            file.write(json.dumps(event) + "\n")
    print(f"Generated {len(events)} product events in {path}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Generate the demo product logs")
    parser.add_argument("path", nargs="?", type=Path, default=Path("out/events.jsonl"))
    generate(parser.parse_args().path)
