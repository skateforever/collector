#!/usr/bin/env python3
"""Emit plausible backup filenames for a given app/domain name to stdout,
one per line. Called by webapp_enum() as a subprocess, piped into a temp
wordlist that gets concatenated with the operator's own -ww wordlists
before gobuster/dirsearch/ffuf run.

Pure function: no I/O besides stdout, easy to test standalone with
`./gen_backup_names.py myapp`. Deliberately keeps the candidate set small
(3 base-name variants x 6 suffixes x 6 extensions = 108 candidates, deduped)
instead of a full cartesian product across every plausible separator/case
variant — a backup-name wordlist this large already covers the common real-
world naming conventions without turning into its own multi-thousand-line
fuzz list.
"""
import sys

EXTENSIONS = [".zip", ".tar.gz", ".sql", ".sql.gz", ".bak", ".old"]
SUFFIXES = ["", "_old", "-backup", "_bak", "-prod", "_v1"]


def variations(name: str):
    stripped = name.replace(".", "").replace("-", "")
    for base in {name, stripped, name[::-1]}:
        for suffix in SUFFIXES:
            for ext in EXTENSIONS:
                yield f"{base}{suffix}{ext}"


def main():
    if len(sys.argv) != 2 or not sys.argv[1].strip():
        print("usage: gen_backup_names.py <app-or-domain-name>", file=sys.stderr)
        sys.exit(1)

    seen = set()
    for v in variations(sys.argv[1]):
        if v not in seen:
            seen.add(v)
            print(v)


if __name__ == "__main__":
    main()
