#!/usr/bin/env python3
"""Apply {"lang": {"dotted.path[i].key": "value"}} to web/_src/locales/<lang>.json.

Usage: python3 web/_src/apply_strings.py strings.json
Paths use dots for objects and [n] for list items. New keys are created.
"""
import json
import re
import sys
from pathlib import Path

LOCALES = Path(__file__).resolve().parent / "locales"


def set_path(obj, path, value):
    parts = re.findall(r"[^.\[\]]+|\[\d+\]", path)
    for i, part in enumerate(parts):
        last = i == len(parts) - 1
        key = int(part[1:-1]) if part.startswith("[") else part
        if last:
            obj[key] = value
        else:
            obj = obj[key]


def main():
    strings = json.loads(Path(sys.argv[1]).read_text())
    for lang, values in strings.items():
        if lang.startswith("_"):
            continue
        f = LOCALES / f"{lang}.json"
        data = json.loads(f.read_text())
        for path, value in values.items():
            set_path(data, path, value)
        f.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
        print(f"{lang}: {len(values)} strings")


if __name__ == "__main__":
    main()
