#!/usr/bin/env python3
"""Writes the index.json files that Ofuq 1.x reads straight from GitHub, so those copies stop.

Ofuq 2 reads the real lists (the index-v2.json copies) through ofuq-store.com with an activation code.
Older versions only ever read index.json; they get:
  - sources/index.json: no sources, so the sources they added from it are removed;
  - banners/index.json: one picture saying this version is stopped and to contact the store;
  - cards/index.json: no pictures.
"""

import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
STOPPED = "https://raw.githubusercontent.com/ufuq-official/ofuq/main/retired/ofuq-1-stopped.png?v=1"
CONTACT = "https://t.me/ofuq_store"

FILES = {
    "sources/index.json": {"sources": []},
    "banners/index.json": {"banners": [{"image": STOPPED, "link": CONTACT}]},
    "cards/index.json": {"cards": []},
}


def main():
    for path, data in FILES.items():
        (ROOT / path).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"{path}: written for Ofuq 1.x (stopped)")


if __name__ == "__main__":
    main()
