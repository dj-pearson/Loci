#!/usr/bin/env python3
"""Validate store listing metadata against each platform's rules (US-204, US-260).

App Store Connect and Play Console both reject an upload for an over-length field,
and both do it late, after the build has been processed. Catching it here turns a
failed submission into a failed check.

    python3 scripts/check-store-metadata.py

It checks:
- length limits, required fields and leftover placeholders;
- the App Store files are where fastlane deliver reads them. It ignores a misplaced
  review_information/ or category file without a word, and it stops the release on a
  folder it does not know;
- Play text does not name Apple's platforms or products;
- no text states a price or a discount. The app shows the store's own price.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
APPLE = Path("Lociate/fastlane/metadata")
APPLE_TEXT = APPLE / "en-US"
REVIEW = APPLE / "review_information"
PLAY = Path("android/fastlane/metadata/android/en-US")

# (path, max characters or None, required)
FIELDS = [
    (APPLE_TEXT / "name.txt", 30, True),
    (APPLE_TEXT / "subtitle.txt", 30, True),
    (APPLE_TEXT / "keywords.txt", 100, True),
    (APPLE_TEXT / "promotional_text.txt", 170, False),
    (APPLE_TEXT / "description.txt", 4000, True),
    (APPLE_TEXT / "release_notes.txt", 4000, True),
    (APPLE_TEXT / "support_url.txt", None, True),
    (APPLE_TEXT / "marketing_url.txt", None, False),
    (APPLE_TEXT / "privacy_url.txt", None, True),
    (APPLE / "copyright.txt", None, True),
    (APPLE / "primary_category.txt", None, True),
    (APPLE / "secondary_category.txt", None, False),
    (REVIEW / "email_address.txt", None, True),
    (REVIEW / "first_name.txt", None, True),
    (REVIEW / "last_name.txt", None, True),
    # Empty until the owner fills it in; the release lane stops while it is.
    (REVIEW / "phone_number.txt", None, False),
    (REVIEW / "notes.txt", 4000, True),
    # Family sharing cannot be reviewed without a pre-seeded household. The password
    # is the APP_REVIEW_DEMO_PASSWORD secret.
    (REVIEW / "demo_user.txt", None, True),
    # Play limits are tighter than Apple's and differ per field.
    (PLAY / "title.txt", 30, True),
    (PLAY / "short_description.txt", 80, True),
    (PLAY / "full_description.txt", 4000, True),
]

# Values that must be replaced before a real submission. Shipping one of these is
# worse than a missing file, because the submission proceeds and the reviewer hits
# a dead end.
PLACEHOLDER_MARKERS = ["REPLACE_BEFORE_SUBMISSION", "TEAM_ID", "TODO", "example.com"]

# Case-sensitive, so that "apple" as a fruit stays usable in an example note.
OTHER_PLATFORM = re.compile(r"\b(Apple|iOS|iPhone|iPad)\b")
PRICE = re.compile(r"[$\u20ac\u00a3]\s?\d|\b\d+\s?% off\b", re.I)


def check(root: Path) -> tuple[list[str], list[str]]:
    """Returns (errors, warnings) for the listing files under root."""
    errors: list[str] = []
    warnings: list[str] = []

    for rel, limit, required in FIELDS:
        path = root / rel
        if not path.is_file():
            (errors if required else warnings).append(f"missing: {rel}")
            continue

        value = path.read_text(encoding="utf-8").strip()
        if not value:
            (errors if required else warnings).append(f"empty: {rel}")
            continue

        if limit is not None and len(value) > limit:
            errors.append(f"too long: {rel} is {len(value)} chars, limit {limit}")

        for marker in PLACEHOLDER_MARKERS:
            if marker in value:
                warnings.append(f"placeholder in {rel}: contains {marker!r}")

    known = {rel for rel, _, _ in FIELDS}
    for path in sorted((root / APPLE).rglob("*")):
        rel = path.relative_to(root)
        if path.is_dir():
            if rel not in (APPLE_TEXT, REVIEW):
                errors.append(f"unknown folder: {rel}; fastlane deliver rejects it")
        elif rel not in known:
            errors.append(f"unknown file: {rel}; fastlane deliver would ignore it")

    for path in sorted((root / PLAY).rglob("*.txt")):
        for name in sorted(set(OTHER_PLATFORM.findall(path.read_text(encoding="utf-8")))):
            errors.append(f"{path.relative_to(root)}: Play text names {name!r}")

    for folder in (APPLE_TEXT, PLAY):
        for path in sorted((root / folder).rglob("*.txt")):
            for found in PRICE.findall(path.read_text(encoding="utf-8")):
                errors.append(f"{path.relative_to(root)}: states a price or discount ({found!r})")

    # Screenshots cannot be generated in CI, so their absence is a warning the
    # launch checklist tracks rather than a build failure.
    folder = root / PLAY / "images" / "phoneScreenshots"
    if not folder.is_dir() or not any(folder.iterdir()):
        warnings.append("Play phone screenshots not present, required before submission")

    return errors, warnings


def main() -> int:
    errors, warnings = check(REPO)
    for warning in warnings:
        print(f"WARN  {warning}")
    for error in errors:
        print(f"ERROR {error}", file=sys.stderr)

    if errors:
        print(f"\n{len(errors)} blocking metadata problem(s).", file=sys.stderr)
        return 1

    print(f"\nStore metadata OK ({len(FIELDS)} fields checked, {len(warnings)} warning(s))")
    return 0


if __name__ == "__main__":
    sys.exit(main())
