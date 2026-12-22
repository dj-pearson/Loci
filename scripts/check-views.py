#!/usr/bin/env python3
"""Fail if a view of the iOS app cannot be reached, named, tapped or enlarged.

    python3 scripts/check-views.py

- US-303: a Button, Menu, Link, NavigationLink or ShareLink that shows only a symbol needs
  an accessibilityLabel, and nothing that can be tapped may be smaller than 44 points.
- US-304: text has no fixed size, so that it follows Dynamic Type.
- US-306: every View is used by something other than its own preview.

Every run first checks that seeded examples of each are found.
"""

from __future__ import annotations

import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_DIR = os.path.join(REPO, "Lociate")

# Only in debug builds, for screenshots. What only it shows, users cannot reach.
DEMO = "Lociate/Utilities/DemoMode.swift"

CONTROL = re.compile(r"\b(Button|Menu|Link|NavigationLink|ShareLink)\s*(?=[({])")
VIEW = re.compile(r"\bstruct (\w+)(?:<[^{]*>)?\s*:\s*(?:[\w., ]*\b)?View\b")
FRAME = re.compile(r"\.frame\(([^)]*)\)")
SIDE = re.compile(r"\b(?:minWidth|minHeight|width|height): (\d+)\b")
FIXED_FONT = re.compile(r"\.system\(size: ([^,)]+)")
PREVIEW = re.compile(r"^#Preview.*?^\}", re.M | re.S)


def blank(match: re.Match) -> str:
    """Nothing, on as many lines."""
    return "\n" * match.group().count("\n")


def clean(source: str) -> str:
    source = PREVIEW.sub(blank, source)
    # URLs have slashes too, so only comments at the start of a line or after a space.
    return re.sub(r"(^|\s)//[^\n]*", r"\1", source)


def closing(source: str, start: int) -> int:
    """The position after the bracket that closes the one at `start`."""
    depth, position = 0, start
    while position < len(source):
        character = source[position]
        if character == '"':
            position = end_of_string(source, position)
            continue
        depth += character in "({["
        depth -= character in ")}]"
        position += 1
        if depth == 0:
            return position
    return position


def end_of_string(source: str, start: int) -> int:
    position = start + 1
    while source[position] != '"':
        if source.startswith("\\(", position):
            position = closing(source, position + 1)
        elif source[position] == "\\":
            position += 2
        else:
            position += 1
    return position + 1


def controls(source: str) -> list[tuple[int, str, str]]:
    """Position, the control up to the end of its closures, and its modifiers."""
    found = []
    for match in CONTROL.finditer(source):
        end = match.end()
        # The arguments, then trailing closures, labelled or not.
        while True:
            trailing = re.compile(r"\s*(?:\w+:\s*)?(?=\{)" if source[end] != "(" else r"").match(source, end)
            if not trailing or source[trailing.end() : trailing.end() + 1] not in ("(", "{"):
                break
            end = closing(source, trailing.end())
            if end >= len(source):
                break
        start_of_modifiers = end
        while modifier := re.compile(r"\s*\.\w+(?=[({])").match(source, end):
            end = modifier.end()
            while end < len(source) and source[end] in "({":
                end = closing(source, end)
                next_closure = re.compile(r"\s*(?:\w+:\s*)?(?=\{)").match(source, end)
                if next_closure:
                    end = next_closure.end()
        found.append((match.start(), source[match.start() : start_of_modifiers], source[start_of_modifiers:end]))
    return found


def problems_in(source: str) -> list[tuple[int, str]]:
    source = clean(source)
    problems = []

    def report(position: int, text: str) -> None:
        problems.append((source.count("\n", 0, position) + 1, text))

    for position, control, modifiers in controls(source):
        name = CONTROL.match(control).group(1)
        # What it shows: everything except what it does.
        shows_symbol = re.search(r"\bImage\(systemName|\bMapButtonLabel\(", control)
        shows_words = re.search(
            r'\b(?:Text|Label|LabeledContent|BusyLabel|\w+Row|\w+View)\(|^\w+\(\s*(?:"|String\(localized|\w*[tT]itle)',
            control,
        )
        if shows_symbol and not shows_words and "accessibilityLabel" not in control + modifiers:
            report(position, f"{name} shows only a symbol and has no accessibilityLabel")
        for frame in FRAME.finditer(control + modifiers):
            small = [int(side) for side in SIDE.findall(frame.group(1)) if int(side) < 44]
            if small:
                report(position, f"{name} has a side of {small[0]} points, below 44")

    for match in FIXED_FONT.finditer(source):
        # A size worked out from the shape around a symbol, which itself scales or is a
        # picture. A plain number is a fixed size.
        if re.fullmatch(r"[\d.]+", match.group(1).strip()):
            report(match.start(), f"fixed font size {match.group(1)}")
    return problems


def unused_views(sources: dict[str, str]) -> list[str]:
    cleaned = {name: clean(source) for name, source in sources.items()}
    everything = "\n".join(source for name, source in cleaned.items() if name != DEMO)
    unused = []
    for name, source in cleaned.items():
        if name == DEMO:
            continue
        for match in VIEW.finditer(source):
            view = match.group(1)
            uses = re.findall(rf"\b{view}\b", everything)
            declarations = re.findall(rf"\b(?:struct|extension) {view}\b", everything)
            own = re.findall(rf"-> {view}\b", everything)
            if len(uses) <= len(declarations) + len(own):
                unused.append(f"{name}  {view} is never shown")
    return unused


SEEDED = {
    'Button { go() } label: { Image(systemName: "trash") }': 1,
    'Button { go() } label: { Image(systemName: "trash") }\n.accessibilityLabel(x)': 0,
    'Button { go() } label: { Label(x, systemImage: "trash") }': 0,
    'ShareLink(item: code) { Image(systemName: "square.and.arrow.up") }': 1,
    'Menu { Text("a") } label: { Image(systemName: "x") }.frame(width: 24, height: 24)': 1,
    'Text("a").font(.system(size: 12))': 1,
    'Image(systemName: "x").font(.system(size: side * 0.4))': 0,
}


def self_test() -> None:
    for source, expected in SEEDED.items():
        if bool(problems_in(source)) != bool(expected):
            sys.exit(f"check-views.py is broken: {source} gave {problems_in(source)}")
    used = "struct A: View { var body: some View { B() } }\nstruct B: View {}\n"
    if unused_views({"x": used}) != ["x  A is never shown"]:
        sys.exit(f"check-views.py is broken: {unused_views({'x': used})}")


def main() -> int:
    self_test()

    sources = {}
    for root, dirs, names in os.walk(APP_DIR):
        dirs.sort()
        for name in sorted(names):
            if name.endswith(".swift"):
                path = os.path.join(root, name)
                with open(path) as file:
                    sources[os.path.relpath(path, REPO)] = file.read()

    problems = [
        f"{name}:{line}  {text}"
        for name, source in sources.items()
        if name != DEMO
        for line, text in problems_in(source)
    ]
    problems += unused_views(sources)

    if problems:
        print(f"{len(problems)} problem(s) with views:", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        return 1

    views = sum(len(VIEW.findall(clean(source))) for source in sources.values())
    print(f"{views} views are in use, named for VoiceOver, large enough and follow Dynamic Type")
    return 0


if __name__ == "__main__":
    sys.exit(main())
