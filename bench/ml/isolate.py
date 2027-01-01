"""Remove evaluation contamination from local Boxime splits before building a vocabulary."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import sys
import tempfile
import unicodedata

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "ml-ctx"))
sys.dont_write_bytecode = True
from corpus.prepare_corpus import CONTACT, clean_text

SPLITS = ("test", "val", "train")
OTP = re.compile(r"(?:验证码|动态码|校验码|一次性密码|\botp\b)", re.I)
MIXED = re.compile("[a-zA-Z]")


def canonical(text):
    normalized = unicodedata.normalize("NFKC", text).casefold()
    return "".join(c for c in normalized if c.isalnum())


class Reserved:
    def __init__(self, cases):
        self.exact = set()
        self.phrases = set()
        for path in cases:
            for case in json.loads(path.read_text(encoding="utf-8")):
                labels = case["expected"]
                for value in [case["input"], *(labels if isinstance(labels, list) else [labels])]:
                    key = canonical(value)
                    if key:
                        self.exact.add(key)
                        if len(key) >= 6:
                            self.phrases.add(key)
        self.pattern = re.compile("|".join(map(re.escape, sorted(self.phrases)))) if self.phrases else None

    def contains(self, key):
        return key in self.exact or (self.pattern is not None and self.pattern.search(key) is not None)


def reserved_cases():
    directory = ROOT / "bench" / "cases"
    return Reserved(directory / name for name in ("core_cases.json", "extended.json", "holdout.json"))


def isolate(source, output, reserved, min_cjk=0.2):
    source, output = Path(source), Path(output)
    if not 0 <= min_cjk <= 1:
        raise ValueError("Invalid CJK ratio")
    if output.exists() or output.is_symlink():
        raise FileExistsError("Output must be a new directory")
    output.parent.mkdir(parents=True, exist_ok=True)
    counts = Counter()
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        stage = Path(tmp) / "splits"
        stage.mkdir()
        (stage / ".gitignore").write_text("*\n", encoding="utf-8")
        # Keep the cross-split index on disk. The index has no source text
        # and disappears before the new output is published.
        db = sqlite3.connect(Path(tmp) / "seen.sqlite")
        try:
            db.execute("CREATE TABLE seen (digest BLOB PRIMARY KEY) WITHOUT ROWID")
            for split in SPLITS:
                filename = split + ".txt"
                with (source / filename).open(encoding="utf-8-sig") as rows, (
                    stage / filename
                ).open("x", encoding="utf-8") as out:
                    for row in rows:
                        counts[split + ".input"] += 1
                        normalized = unicodedata.normalize("NFKC", row)
                        if CONTACT.search(normalized) or OTP.search(normalized):
                            counts[split + ".contact_or_code"] += 1
                            continue
                        text = clean_text(normalized, min_cjk_ratio=min_cjk)
                        if not text:
                            counts[split + ".filtered"] += 1
                            continue
                        key = canonical(text)
                        if reserved.contains(key):
                            counts[split + ".benchmark"] += 1
                            continue
                        digest = hashlib.blake2b(key.encode(), digest_size=16).digest()
                        if not db.execute("INSERT OR IGNORE INTO seen VALUES (?)", (digest,)).rowcount:
                            counts[split + ".duplicate"] += 1
                            continue
                        out.write(text + "\n")
                        counts[split + ".kept"] += 1
                        if MIXED.search(text):
                            counts[split + ".mixed"] += 1
                db.commit()
        finally:
            db.close()
        if not counts["train.kept"]:
            raise ValueError("No training rows remain")
        stage.rename(output)
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--min-cjk", type=float, default=0.2)
    args = parser.parse_args()
    print(json.dumps(isolate(args.input, args.output, reserved_cases(), args.min_cjk), sort_keys=True))
