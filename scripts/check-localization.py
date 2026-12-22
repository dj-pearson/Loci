#!/usr/bin/env python3
"""Fail if user-facing text cannot be translated properly (US-211, US-307).

CLAUDE.md requires `String(localized:)` for every user-facing string. Without an
enforced check the rule erodes one `Text("Save")` at a time, and each one is
invisible until a translator asks why a screen is half-English.

    python3 scripts/check-localization.py

Deliberately narrow. It flags literals passed to the SwiftUI initializers that
render text, and allows the cases where localizing would be wrong or pointless:
punctuation and separators, bare interpolations (the plural rule belongs on the
phrase, not the number), the brand name, and SF Symbol identifiers.

Text that does go through the catalog must also be translatable:

- "(s)" and the like, because other languages have more plural forms than two;
- a number in `String(localized:)`, because its phrase then has no plural forms. Use
  `String(localized: "key", count:)`, or `.formatted()` where the number changes nothing;
- phrases joined with `+`, because the word order differs between languages.

Every run first checks that seeded examples of each are found.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_DIR = os.path.join(REPO, "Lociate")
CATALOG = os.path.join(APP_DIR, "Localizable.xcstrings")

_spec = importlib.util.spec_from_file_location(
    "generate_string_catalog", os.path.join(REPO, "scripts", "generate-string-catalog.py")
)
_generator = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_generator)
localized_literals = _generator.localized_literals

# Initializers whose first argument renders as visible text.
FLAGGED = re.compile(
    r'\b(Text|Label|Button|TextField|SecureField|Toggle|Picker|Section|'
    r'navigationTitle|ContentUnavailableView)\(\s*"((?:[^"\\]|\\.)*)"'
)

BRAND_TERMS = {"Lociate", "Loci"}


def is_allowed(literal: str) -> bool:
    stripped = literal.strip()

    # Empty, whitespace, or pure punctuation/separators.
    if not stripped or not any(ch.isalnum() for ch in stripped):
        return True

    # Bare interpolation such as "\(count)" — the surrounding phrase is what needs
    # a plural rule, and there is nothing here to translate.
    if re.fullmatch(r'(\\\([^)]*\)|[\s\d/·,.:%-]|\\\(|\))+', stripped):
        return True

    # A literal that is *only* the brand name is a proper noun.
    if stripped in BRAND_TERMS:
        return True

    # SF Symbol names: lowercase, dot-separated, no spaces.
    if re.fullmatch(r'[a-z0-9]+(\.[a-z0-9]+)+', stripped):
        return True

    return False


PLURAL_SUFFIX = re.compile(r"\w\((?:s|es|ies)\)")
# Names that hold a whole number, unless the expression formats it.
NUMBER = re.compile(
    r"(?:^|\.|\b)(?:count|\w+Count|index|total|current|percent|max[A-Z]\w*|number|days|hours|minutes|seconds)$"
    r"|^Int\(|^\d+$|\bcount\s*[-+*/]"
)
# "a" + x and x + "a", inside something that shows text.
JOINED = re.compile(
    r"\b(?:Text|Label|Button|navigationTitle|accessibility(?:Label|Hint|Value))\("
    r"[^\n]*(?:\"\)?\s*\+|\+\s*(?:\"|String\(localized))"
)
PREVIEW = re.compile(r"^#Preview.*?^\}", re.M | re.S)
COMMENT = re.compile(r"\s*(//|\*|/\*)")


def problems_in(source: str) -> list[tuple[int, str]]:
    """The line and description of everything wrong in Swift source."""
    problems = []
    # Nobody but developers sees a preview. Blank lines keep the line numbers right.
    source = PREVIEW.sub(lambda match: "\n" * match.group().count("\n"), source)
    for lineno, line in enumerate(source.split("\n"), 1):
        # Comments quote code, including the very literals a story removed.
        if COMMENT.match(line):
            continue
        if JOINED.search(line):
            problems.append((lineno, "joins text with +: " + line.strip()))
        # A line already routing through the catalog is fine even if it also contains a
        # literal (e.g. an accessibility label alongside a symbol).
        if "String(localized:" in line:
            continue
        for match in FLAGGED.finditer(line):
            if not is_allowed(match.group(2)):
                problems.append((lineno, f'not localized: {match.group(1)}("{match.group(2)}")'))

    for position, key, expressions in localized_literals(source):
        lineno = source.count("\n", 0, position) + 1
        if COMMENT.match(source.split("\n")[lineno - 1]):
            continue
        if PLURAL_SUFFIX.search(key):
            problems.append((lineno, f'plural written as a suffix: "{key}"'))
        for expression in expressions:
            if NUMBER.search(expression.strip()):
                problems.append((lineno, f'number without plural forms: \\({expression}) in "{key}"'))
    return problems


def problems_in_catalog(strings: dict) -> list[str]:
    problems = []
    for key, entry in strings.items():
        units = json.dumps(entry)
        if PLURAL_SUFFIX.search(key) or PLURAL_SUFFIX.search(units):
            problems.append(f'plural written as a suffix: "{key}"')
        plural = [
            language.get("variations", {}).get("plural", {})
            for language in entry.get("localizations", {}).values()
        ]
        counts = "%lld" in key or "%d" in key or "%lld" in units
        if counts and not (plural and all("one" in p and "other" in p for p in plural)):
            problems.append(f'number without plural forms: "{key}"')
    return problems


SEEDED = {
    'Text("Save")': 1,
    'Text(String(localized: "Save"))': 0,
    'String(localized: "%s file(s) deleted.")' % r"\(names)": 1,
    'String(localized: "%s notes")' % r"\(loci.count)": 1,
    'String(localized: "%s notes")' % r"\(loci.count.formatted())": 0,
    'String(localized: "note_count", count: loci.count)': 0,
    'Text(String(localized: "Shared by ") + name)': 1,
    'Text("by " + name)': 1,
}
SEEDED_CATALOG = {
    "%lld notes": {},
    "%@ file(s)": {},
    "note_count": {"localizations": {"en": {"variations": {"plural": {
        "other": {"stringUnit": {"value": "%lld notes"}}}}}}},
}


def self_test() -> None:
    for source, expected in SEEDED.items():
        found = problems_in(source)
        if bool(found) != bool(expected):
            sys.exit(f"check-localization.py is broken: {source} gave {found}")
    if len(problems_in_catalog(SEEDED_CATALOG)) != len(SEEDED_CATALOG):
        sys.exit("check-localization.py is broken: it accepts a catalog without plural forms")


def main() -> int:
    self_test()

    problems = []
    for path in _generator.swift_sources():
        name = os.path.relpath(path, REPO)
        # Only developers see the sample notes in it.
        if name == "Lociate/Utilities/DemoMode.swift":
            continue
        problems += [f"{name}:{line}  {text}" for line, text in problems_in(open(path).read())]
    problems += [
        f"{os.path.relpath(CATALOG, REPO)}  {text}"
        for text in problems_in_catalog(json.load(open(CATALOG))["strings"])
    ]

    if problems:
        print(f"{len(problems)} problem(s) with user-facing text:\n", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        print(
            "\nFix them, then regenerate the catalog:\n"
            "  python3 scripts/generate-string-catalog.py",
            file=sys.stderr,
        )
        return 1

    print("All user-facing text is in the catalog, with plural forms where it counts")
    return 0


if __name__ == "__main__":
    sys.exit(main())
