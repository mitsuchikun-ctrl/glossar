#!/usr/bin/env python3
"""Fails if a string passed to L10n.tr("…") in Sources/ has no zh-Hans entry, if the format specifiers differ,
or if a zh-Hans key appears as a string literal nowhere in Sources/ (unused translation, C19).
Keys built or translated indirectly (e.g. L10n.tr(hint)) are found because the check looks for the literal anywhere
in Sources/ outside the dictionaries; genuinely dynamic keys go in scripts/l10n_dynamic_keys.txt (one per line).
Run by build.sh."""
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

def strip_comments(src):
    """Source without // comments (a // inside a string literal stays)."""
    out = []
    for line in src.splitlines():
        in_str = False
        i = 0
        while i < len(line):
            c = line[i]
            if in_str:
                if c == "\\":
                    i += 1
                elif c == '"':
                    in_str = False
            elif c == '"':
                in_str = True
            elif c == "/" and line[i:i + 2] == "//":
                line = line[:i]
                break
            i += 1
        out.append(line)
    return "\n".join(out)

used = {}
literals = set()
for f in sources.rglob("*.swift"):
    if f in dict_files:
        continue
    text = strip_comments(f.read_text())
    for m in re.finditer(LIT, text):
        literals.add(unescape(m.group(1)))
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
allow_file = root / "scripts/l10n_dynamic_keys.txt"
allow = set()
if allow_file.exists():
    allow = {l.rstrip("\n") for l in allow_file.read_text().splitlines() if l.strip() and not l.startswith("#")}
for key in sorted(entries):
    if key not in literals and key not in allow:
        print(f"error: unused zh-Hans key {key!r}: no string literal in Sources uses it; delete it (or list it in scripts/l10n_dynamic_keys.txt)", file=sys.stderr)
        bad = True
sys.exit(1 if bad else 0)
