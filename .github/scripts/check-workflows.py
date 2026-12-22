#!/usr/bin/env python3
"""Policy checks for .github/workflows that actionlint does not make.

    python3 .github/scripts/check-workflows.py [directory]

This repository is public and has a self-hosted Mac. The rules keep code from a pull
request off that machine, keep operator input out of shell source, and keep every
action pinned. They catch our own mistakes. A pull request can edit the workflow it
runs, so the repository settings listed in SECURITY.md are the actual boundary.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[2]

PR_EVENTS = {"pull_request", "pull_request_target", "issue_comment", "pull_request_review",
             "pull_request_review_comment"}
HOSTED_LABEL = re.compile(r"^(ubuntu|macos|windows)-(latest|\d[\w.-]*)$")
# The one expression allowed beside a literal label. A pull request's github.ref is
# refs/pull/N/merge, so this resolves to the hosted image for every pull request.
MASTER_ONLY_MAC = re.compile(
    r"^\$\{\{ github\.ref == 'refs/heads/master' && vars\.RUNNER_MACOS "
    r"\|\| 'macos-\d+' \}\}$")
PINNED = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")
VERSION_COMMENT = re.compile(r"@[0-9a-f]{40}\s+#\s*v\d")
# An iOS build number must come from the Fastfile. github.run_number counts per
# workflow, so two workflows hand App Store Connect the same number.
IOS_RELEASE = {"testflight.yml", "release.yml"}


def triggers(workflow: dict) -> set[str]:
    # YAML 1.1 reads a bare `on:` key as the boolean True.
    on = workflow.get("on", workflow.get(True))
    if isinstance(on, str):
        return {on}
    return set(on or ())


def check(path: Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    workflow = yaml.safe_load(text)
    problems: list[str] = []

    def report(message: str) -> None:
        problems.append(f"{path.name}: {message}")

    events = triggers(workflow)
    if "pull_request_target" in events:
        report("pull_request_target runs with secrets on behalf of a fork; do not use it")
    if "permissions" not in workflow:
        report("no top-level permissions block")
    if path.name in IOS_RELEASE and "github.run_number" in text:
        report("github.run_number must not be used as an iOS build number")

    for name, job in workflow.get("jobs", {}).items():
        if events & PR_EVENTS:
            if "uses" in job:
                report(f"job '{name}' calls a reusable workflow from a pull request trigger")
            labels = job.get("runs-on", [])
            labels = [labels] if isinstance(labels, str) else labels
            if not isinstance(labels, list) or not all(
                isinstance(label, str)
                and (HOSTED_LABEL.match(label) or MASTER_ONLY_MAC.match(label))
                for label in labels
            ):
                report(f"job '{name}' can run on a pull request, so runs-on must be a literal "
                       f"GitHub-hosted label or the master-only Mac expression, not {labels!r}")
        for step in job.get("steps", []):
            label = step.get("name") or step.get("uses") or "unnamed step"
            script = step.get("run", "")
            if "${{" in script:
                report(f"'{label}' expands an expression inside run:; pass it through env:")
            if re.search(r"\|\|\s*(true|:)(\s|$)", script):
                report(f"'{label}' discards a failure with '|| true'")
            if step.get("continue-on-error"):
                report(f"'{label}' sets continue-on-error")

    for number, line in enumerate(text.splitlines(), 1):
        match = re.match(r"\s*(?:-\s+)?uses:\s*(\S+)", line)
        if not match or match[1].startswith("./"):
            continue
        if not PINNED.match(match[1]):
            report(f"line {number}: {match[1]} is not pinned to a commit SHA")
        elif not VERSION_COMMENT.search(line):
            report(f"line {number}: {match[1]} needs a '# vX.Y.Z' comment")
    return problems


def main() -> int:
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / ".github" / "workflows"
    files = sorted([*root.glob("*.yml"), *root.glob("*.yaml")])
    if not files:
        print(f"No workflows found in {root}", file=sys.stderr)
        return 1
    problems = [problem for path in files for problem in check(path)]
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        return 1
    print(f"{len(files)} workflows pass the policy checks.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
