#!/usr/bin/env python3
"""Fails if a string passed to L10n.tr("…") in Sources/ has no zh-Hans entry, or if the format specifiers differ.
Run by build.sh. Dynamic keys (non-literals) can't be checked here."""
import re, sys, pathlib

root = pathlib.Path(__file__).resolve().parent.parent
sources = root / "Sources"
dict_files = sorted((sources / "AIReader/Localization").glob("L10nZhHans*.swift"))

LIT = r'"((?:[^"\\]|\\.)*)"'

def unescape(s):
    s = re.sub(r'\\u\{([0-9a-fA-F]+)\}', lambda m: chr(int(m.group(1), 16)), s)
    return s.replace('\\"', '"').replace('\\n', '\n').replace('\\\\', '\\')

def specs(s):
    return sorted(re.findall(r'%(?:\d+\$)?[@dfsl]+', s))

used = {}
for f in sources.rglob("*.swift"):
    if f in dict_files:
        continue
    text = "\n".join(l for l in f.read_text().splitlines() if not l.lstrip().startswith("//"))
    for m in re.finditer(r'L10n\.tr\(\s*' + LIT, text, re.S):
        used.setdefault(unescape(m.group(1)), f.relative_to(root))

entries = {}
for df in dict_files:
    for m in re.finditer(r'^\s*' + LIT + r'\s*:\s*' + LIT + r'\s*,?\s*$', df.read_text(), re.M):
        entries[unescape(m.group(1))] = unescape(m.group(2))

bad = False
for key, f in sorted(used.items()):
    if key not in entries:
        print(f"error: missing zh-Hans translation for {key!r} (used in {f}); add it to L10nZhHans.swift", file=sys.stderr)
        bad = True
    elif specs(key) != specs(entries[key]):
        print(f"error: format specifiers differ for {key!r}", file=sys.stderr)
        bad = True
sys.exit(1 if bad else 0)
