"""Each rule must reject the mistake it was written for."""

import importlib.util
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

# Leave no __pycache__ in the tree.
sys.dont_write_bytecode = True
SCRIPTS = Path(__file__).resolve().parents[1]
SHA = "a" * 40


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


workflows = load("check-workflows")
docs = load("check-docs")

GOOD = f"""
on:
  pull_request:
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@{SHA} # v7.0.1
      - name: greet
        env:
          WHO: ${{{{ github.actor }}}}
        run: echo "$WHO"
"""


class WorkflowPolicy(unittest.TestCase):
    def problems(self, text, name="ci.yml"):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / name
            path.write_text(text, encoding="utf-8")
            return "\n".join(workflows.check(path))

    def test_accepts_a_compliant_workflow(self):
        self.assertEqual(self.problems(GOOD), "")

    def test_rejects_anything_but_a_hosted_label_on_pull_requests(self):
        for label in ("self-hosted", "pearson-mac", "[self-hosted, macOS]", "{group: macs}",
                      "${{ vars.RUNNER_MACOS || 'macos-15' }}", "${{ matrix.os }}",
                      "${{ github.ref != 'refs/heads/master' && vars.RUNNER_MACOS || 'macos-26' }}",
                      "${{ github.head_ref == 'master' && vars.RUNNER_MACOS || 'macos-26' }}",
                      "${{ github.ref == 'refs/heads/master' && vars.RUNNER_MACOS || 'pearson-mac' }}"):
            with self.subTest(label):
                self.assertIn("runs-on", self.problems(GOOD.replace("ubuntu-latest", label)))

    def test_allows_the_mac_for_master_only(self):
        text = GOOD.replace(
            "ubuntu-latest",
            "${{ github.ref == 'refs/heads/master' && vars.RUNNER_MACOS || 'macos-26' }}")
        self.assertEqual(self.problems(text), "")

    def test_allows_the_self_hosted_mac_on_push(self):
        text = GOOD.replace("pull_request:", "push:").replace(
            "ubuntu-latest", "${{ vars.RUNNER_MACOS || 'macos-15' }}")
        self.assertEqual(self.problems(text), "")

    def test_rejects_other_mistakes(self):
        cases = {
            "pull_request_target": GOOD.replace("pull_request:", "pull_request_target:"),
            "permissions": GOOD.replace("permissions:\n  contents: read\n", ""),
            "not pinned": GOOD.replace(f"@{SHA}", "@v7"),
            "comment": GOOD.replace(" # v7.0.1", ""),
            "inside run": GOOD.replace('echo "$WHO"', "echo ${{ inputs.version }}"),
            "|| true": GOOD.replace('echo "$WHO"', "./gradlew ktlintCheck || true"),
        }
        for expected, text in cases.items():
            with self.subTest(expected):
                self.assertIn(expected, self.problems(text))

    def test_rejects_run_number_as_an_ios_build_number(self):
        text = GOOD.replace("github.actor", "github.run_number")
        self.assertIn("run_number", self.problems(text, "testflight.yml"))
        self.assertEqual(self.problems(text, "android-release.yml"), "")


class DocumentedSecrets(unittest.TestCase):
    used = {"release.yml": {"ASC_KEY_ID"}, "testflight.yml": {"ASC_KEY_ID", "SENTRY_DSN"},
            "android-release.yml": {"MAPS_API_KEY"}}

    def table(self, rows):
        return f"<!-- ci-secrets:start -->\n{rows}\n<!-- ci-secrets:end -->"

    def test_table_must_match_both_ways(self):
        good = ("| `ASC_KEY_ID` | yes | release.yml, testflight.yml |\n"
                "| `SENTRY_DSN` | no | testflight.yml |\n| `MAPS_API_KEY` | yes | android-release.yml |")
        self.assertEqual(docs.check_table(self.table(good), self.used), [])
        self.assertEqual(len(docs.check_table(self.table(good + "\n| `OLD_NAME` | yes | release.yml |"),
                                              self.used)), 1)
        self.assertEqual(len(docs.check_table(self.table(good.replace("release.yml, test", "test")),
                                              self.used)), 1)

    def test_checklist_reports_a_secret_no_workflow_reads(self):
        text = ("## 7. Secrets\n**iOS (testflight.yml)**\n- [ ] `ASC_KEY_ID`, `SENTRY_DSN`\n"
                "**iOS (release.yml)**\n- [ ] `ASC_KEY_ID`, `GHOST_SECRET`\n"
                "**Android (android-release.yml)**\n- [ ] `MAPS_API_KEY`\n## 8. Next\n")
        self.assertEqual(docs.check_checklist(text, self.used), [
            "LAUNCH_CHECKLIST.md section 7: GHOST_SECRET is listed but not read by release.yml"])

    def test_the_launch_documents_link_to_the_play_guide(self):
        linked = {name: "[guide](android/PLAY_CONSOLE.md)" for name in docs.NEEDS_PLAY_GUIDE}
        self.assertEqual(docs.check_play_guide(linked), [])
        for name in linked:
            with self.subTest(name):
                for text in ("See android/PLAY_CONSOLE.md", "```\n[guide](android/PLAY_CONSOLE.md)\n```"):
                    self.assertIn(name, docs.check_play_guide(linked | {name: text})[0])

    def test_nobody_is_told_to_share_one_play_service_account(self):
        text = "Add a Google Play app with the package and the Play service account."
        self.assertIn("one for RevenueCat", docs.check_references("README.md", {"README.md": text})[0])

    def test_anchors_follow_github(self):
        self.assertEqual(docs.anchors("## A & B: `c`\n## A & B: `c`\n```\n# no\n```\n"),
                         {"a--b-c", "a--b-c-1"})


class ShellScripts(unittest.TestCase):
    def run_script(self, name, *args, stubs=None, **env):
        with tempfile.TemporaryDirectory() as directory:
            for command, body in (stubs or {}).items():
                path = Path(directory) / command
                path.write_text("#!/usr/bin/env bash\n" + body, encoding="utf-8")
                path.chmod(path.stat().st_mode | stat.S_IEXEC)
            return subprocess.run(
                ["bash", str(SCRIPTS / name), *args], capture_output=True, text=True,
                env={**os.environ, "PATH": f"{directory}:{os.environ['PATH']}", **env})

    def test_version_validation(self):
        self.assertEqual(self.run_script("validate-version.sh", "1.0.12").returncode, 0)
        for version in ("", "1.0", "1.0; id", "1.0.0\nid", "v1.0.0", "$(id)", "1.0.0-beta1"):
            with self.subTest(version):
                self.assertNotEqual(self.run_script("validate-version.sh", version).returncode, 0)

    def test_green_ci_gate(self):
        for state, code in (("completed/success", 0), ("completed/failure", 1),
                            ("completed/skipped", 1), ("in_progress/null", 1), ("missing", 1)):
            with self.subTest(state):
                result = self.run_script(
                    "require-green-ci.sh", SHA, "ci.yml", "ios-ci.yml", stubs={"gh": f"echo {state}"},
                    GITHUB_REPOSITORY="o/r", GREEN_CI_ATTEMPTS="2", GREEN_CI_DELAY="0")
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)

    def test_green_ci_gate_takes_any_successful_run_of_the_commit(self):
        for states, code in (("completed/cancelled completed/success", 0),
                             ("in_progress/null completed/success", 0),
                             ("completed/failure in_progress/null", 1),
                             ("completed/cancelled completed/failure", 1)):
            with self.subTest(states):
                result = self.run_script(
                    "require-green-ci.sh", SHA, "ci.yml", stubs={"gh": f"echo {states}"},
                    GITHUB_REPOSITORY="o/r", GREEN_CI_ATTEMPTS="2", GREEN_CI_DELAY="0")
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        result = self.run_script(
            "require-green-ci.sh", SHA, "ci.yml", stubs={"gh": "echo missing"},
            GITHUB_REPOSITORY="o/r", GREEN_CI_ATTEMPTS="1", GREEN_CI_DELAY="0")
        self.assertIn("never ran on a push", result.stdout)

    def test_required_secrets_are_named_when_missing(self):
        result = self.run_script("require-secrets.sh", "IOS_TEAM_ID", "IOS_ASC_KEY_ID", "APP_REVIEW_PHONE",
                                 IOS_TEAM_ID="ABCDE12345", IOS_ASC_KEY_ID="", APP_REVIEW_PHONE="")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Missing GitHub secrets: IOS_ASC_KEY_ID APP_REVIEW_PHONE.", result.stdout)
        result = self.run_script("require-secrets.sh", "IOS_TEAM_ID", IOS_TEAM_ID="ABCDE12345")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_xcode_selection(self):
        # The stub answers with the SDK that matches DEVELOPER_DIR, or the default one.
        xcrun = ('case "${DEVELOPER_DIR:-}" in *Xcode_26.2*) echo 26.2;; *Xcode_16*) echo 18.5;;'
                 ' *) echo "$DEFAULT_SDK";; esac')
        stubs = {"xcrun": xcrun, "xcodebuild": "echo Xcode"}
        with tempfile.TemporaryDirectory() as apps:
            for app in ("Xcode_16.4.app", "Xcode_26.2.app"):
                (Path(apps) / app).mkdir()
            exported = Path(apps) / "env"
            result = self.run_script("select-xcode.sh", "26", stubs=stubs, DEFAULT_SDK="18.5",
                                     XCODE_APPLICATIONS_DIR=apps, GITHUB_ENV=str(exported))
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("Xcode_26.2.app/Contents/Developer", exported.read_text())
            result = self.run_script("select-xcode.sh", "27", stubs=stubs, DEFAULT_SDK="18.5",
                                     XCODE_APPLICATIONS_DIR=apps)
            self.assertEqual(result.returncode, 1)

    def test_slack_message_is_valid_json(self):
        result = self.run_script("notify-slack.sh", 'say "hi" `x` $y', stubs={"curl": "cat"},
                                 SLACK_WEBHOOK_URL="https://example.test")
        self.assertIn(r'"say \"hi\" `x` $y"', result.stdout)
        self.assertEqual(self.run_script("notify-slack.sh", "x", SLACK_WEBHOOK_URL="").returncode, 0)


if __name__ == "__main__":
    sys.exit(unittest.main())
