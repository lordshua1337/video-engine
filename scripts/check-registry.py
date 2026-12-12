#!/usr/bin/env python3
import json
from pathlib import Path
from string import ascii_uppercase

root = Path(__file__).resolve().parent.parent
registry = json.loads((root / "engineering" / "capabilities.json").read_text())
features = registry["features"]
expected = {f"{letter}{number:02d}" for letter in ascii_uppercase[:25] for number in range(1, 11)}
assert len(features) == len(expected) == 250
assert {row["id"] for row in features} == expected
assert all(row["name"] and row["acceptance"] and row["status"] in registry["statuses"] for row in features)
assert all(row["evidence"] for row in features if row["status"] != "planned")
print({state: sum(row["status"] == state for row in features) for state in registry["statuses"]})
