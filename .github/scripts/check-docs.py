#!/usr/bin/env python3
"""Checks the operator docs against the workflows and against each other.

    python3 .github/scripts/check-docs.py

- The secrets table in DEPLOYMENT.md lists exactly the secrets each workflow reads.
- LAUNCH_CHECKLIST.md section 7 lists the same secrets under each release workflow.
- Relative links, heading anchors and "section N" references resolve.
- The launch documents link to the Google Play guide.
- Names that no longer exist do not come back.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
DOCS = ["README.md", "DEPLOYMENT.md", "LAUNCH_RUNBOOK.md", "LAUNCH_CHECKLIST.md", "SECURITY.md"]
# Whoever launches the app reads these. The guide has steps that take weeks.
PLAY_GUIDE = "android/PLAY_CONSOLE.md"
NEEDS_PLAY_GUIDE = ["DEPLOYMENT.md", "LAUNCH_RUNBOOK.md", "LAUNCH_CHECKLIST.md"]
SECRET = r"[A-Z][A-Z0-9_]{3,}"
TABLE = re.compile(r"<!-- ci-secrets:start -->(.*?)<!-- ci-secrets:end -->", re.S)
STALE = {
    r"\bpearsonmedia/lociate-ios\b": "the repository is dj-pearson/Loci",
    r"\bdeploy\.yml\b": "deploy.yml was merged into testflight.yml",
    r"\bREQUEST_SIGNING_KEY\b": "request signing was removed",
    r"\bAPP_STORE_CONNECT_API_(?:KEY_ID|ISSUER_ID|KEY_CONTENT|KEY_\*)": "the secrets are IOS_ASC_*",
    r"\bASC_(?:API_KEY|KEY_ID|ISSUER_ID)\b": "the secrets are IOS_ASC_KEY_BASE64, IOS_ASC_KEY_ID and IOS_ASC_ISSUER_ID",
    r"\bMATCH_[A-Z_]+|create_certificates|fastlane match private": "signing is automatic; match is gone",
    r"phone_number\.txt": "the App Review phone number is the APP_REVIEW_PHONE secret",
    r"(?i)\bpush(?:es)? to `?main\b": "the default branch is master, and work lands on develop",
    r"functions\.lociate\.app": "the edge host is edge.lociate.app",
    r"(?i)\bthe (?:Google )?Play service account\b": "there are two: one for GitHub, one for RevenueCat",
}


def workflow_secrets(directory: Path) -> dict[str, set[str]]:
    found = {}
    for path in sorted(directory.glob("*.yml")):
        names = set(re.findall(r"\bsecrets\.(" + SECRET + r")", path.read_text(encoding="utf-8")))
        found[path.name] = names - {"GITHUB_TOKEN"}
    return found


def check_table(text: str, used: dict[str, set[str]]) -> list[str]:
    match = TABLE.search(text)
    if not match:
        return ["DEPLOYMENT.md: the ci-secrets table markers are missing"]
    documented: dict[str, set[str]] = {}
    for line in match[1].splitlines():
        cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
        name = re.fullmatch(r"`(" + SECRET + r")`", cells[0])
        if name and len(cells) >= 3:
            documented[name[1]] = set(re.findall(r"[\w-]+\.yml", cells[2]))
    problems = []
    for name in sorted(documented.keys() | set().union(*used.values())):
        actual = {workflow for workflow, names in used.items() if name in names}
        claimed = documented.get(name)
        if claimed is None:
            problems.append(f"DEPLOYMENT.md: {name} is read by {sorted(actual)} but not in the table")
        elif claimed != actual:
            problems.append(f"DEPLOYMENT.md: {name} is listed for {sorted(claimed)}, "
                            f"but is read by {sorted(actual)}")
    return problems


def check_checklist(text: str, used: dict[str, set[str]]) -> list[str]:
    section = re.search(r"^## 7\. .*?(?=^## )", text, re.S | re.M)
    if not section:
        return ["LAUNCH_CHECKLIST.md: section 7 is missing"]
    problems = []
    listed: dict[str, set[str]] = {}
    for block in re.split(r"^(?=\*\*)", section[0], flags=re.M):
        heading, _, body = block.partition("\n")
        workflows = re.findall(r"[\w-]+\.yml", heading) if heading.startswith("**") else []
        for workflow in workflows:
            names = re.findall(r"`(" + SECRET + r")`", body)
            listed.setdefault(workflow, set()).update(names)
    for workflow, names in listed.items():
        for name in sorted(names ^ used.get(workflow, set())):
            where = "is listed but not read by" if name in names else "is missing but read by"
            problems.append(f"LAUNCH_CHECKLIST.md section 7: {name} {where} {workflow}")
    for workflow in ("android-release.yml", "release.yml", "testflight.yml"):
        if workflow not in listed:
            problems.append(f"LAUNCH_CHECKLIST.md section 7: no heading names {workflow}")
    return problems


def prose(text: str) -> str:
    """The document with fenced code blanked, keeping line numbers."""
    return re.sub(r"^\s*```.*?^\s*```", lambda m: "\n" * m[0].count("\n"), text, flags=re.S | re.M)


def anchors(text: str) -> set[str]:
    seen: dict[str, int] = {}
    result = set()
    for heading in re.findall(r"^#{1,6}\s+(.+?)\s*$", prose(text), re.M):
        heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading)
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        result.add(f"{slug}-{count}" if count else slug)
    return result


def section_numbers(text: str) -> set[str]:
    return set(re.findall(r"^#{2,4}\s+(\d+[a-z]?(?:\.\d+)*)\b", prose(text), re.M))


def check_references(name: str, docs: dict[str, str]) -> list[str]:
    problems = []
    text = prose(docs[name])
    # Section 4 of the checklist is generated from prd.json and quotes old findings.
    if name == "LAUNCH_CHECKLIST.md":
        text = re.sub(r"^## 4\. .*?(?=^## 5\.)", "", text, flags=re.S | re.M)
    for target in re.findall(r"\]\(([^)\s]+)\)", text):
        if re.match(r"[a-z]+:", target):
            continue
        path, _, anchor = target.partition("#")
        if path and not (REPO / path).exists():
            problems.append(f"{name}: link to {path}, which does not exist")
            continue
        destination = path or name
        if anchor and destination.endswith(".md"):
            content = docs.get(destination) or (REPO / destination).read_text(encoding="utf-8")
            if anchor not in anchors(content):
                problems.append(f"{name}: no heading for {target}")
    pattern = r"(?:`?(\w+\.md)`?\s*)?\u00a7(\d+[a-z]?(?:\.\d+)*)"
    for document, number in re.findall(pattern, text):
        content = docs.get(document or name)
        if content is not None and number not in section_numbers(content):
            problems.append(f"{name}: {document or name} has no section {number}")
    for pattern, reason in STALE.items():
        for found in re.findall(pattern, re.sub(r"^\s*```\w*$", "", docs[name], flags=re.M)):
            problems.append(f"{name}: '{found}' is stale; {reason}")
    return problems


def check_play_guide(docs: dict[str, str]) -> list[str]:
    return [f"{name}: no link to {PLAY_GUIDE}" for name in NEEDS_PLAY_GUIDE
            if f"]({PLAY_GUIDE})" not in prose(docs[name])]


def main() -> int:
    used = workflow_secrets(REPO / ".github" / "workflows")
    docs = {name: (REPO / name).read_text(encoding="utf-8") for name in DOCS}
    problems = check_table(docs["DEPLOYMENT.md"], used)
    problems += check_checklist(docs["LAUNCH_CHECKLIST.md"], used)
    problems += check_play_guide(docs)
    for name in DOCS:
        problems += check_references(name, docs)
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        return 1
    print(f"{len(DOCS)} documents match the {len(used)} workflows.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
