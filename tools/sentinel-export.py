#!/usr/bin/env python3
"""Turns TF2 Sentinel's accounts.json into the list the eternal_sentinel plugin reads.

    tools/sentinel-export.py path/to/TF2-Sentinel/docs/data/accounts.json build/sentinel.txt

Only high and very_high confidence become known cheaters (H). Medium becomes a chat note (M).
Low, very_low and unscored are left out. The output stays on the server, never in git.
"""
import json
import sys
from pathlib import Path

TIERS = {"very_high": "H", "high": "H", "medium": "M"}


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    accounts = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    out = Path(sys.argv[2])
    out.parent.mkdir(parents=True, exist_ok=True)

    lines, counts = [], {"H": 0, "M": 0}
    for acc in accounts:
        tier = TIERS.get(acc.get("confidence_tier", ""))
        sid = str(acc.get("steamid64", "")).strip()
        if tier and sid.isdigit():
            lines.append(f"{sid} {tier}")
            counts[tier] += 1
    out.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"sentinel: {counts['H']} known cheaters, {counts['M']} medium -> {out}")


if __name__ == "__main__":
    main()
