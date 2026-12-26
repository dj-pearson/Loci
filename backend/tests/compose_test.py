#!/usr/bin/env python3
"""Static checks of the compose files, the Kong config and the runbook (US-248 to US-251).

    python3 backend/tests/compose_test.py

Needs the docker compose plugin and no running Docker. backend/tests/stack/ boots the
same files for real; this one takes seconds and says exactly what is wrong.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
BACKEND = REPO / "backend"
DEV = BACKEND / "docker-compose.yml"
PROD = BACKEND / "docker-compose.prod.yml"

# What each image can run as a health check, from `command -v` inside that image.
# postgrest is one static binary with no shell. A new tag has to be looked at again.
BINARIES = {
    "postgis/postgis:15-3.4-alpine": {"pg_isready", "psql", "bash", "wget"},
    "supabase/gotrue:v2.200.0": {"wget"},
    "postgrest/postgrest:v14.18": {"postgrest"},
    "supabase/storage-api:v1.112.31": {"wget", "node"},
    "kong:3.9.5": {"kong", "bash"},
    "redis:7-alpine": {"redis-cli", "wget"},
    "node:24-alpine": {"node", "wget"},
}

# The first version without the known holes: sign-in with a forged Apple token
# (GHSA-v36f-qvww-8w8m) and with an unchecked OAuth token (GHSA-3vm6-7667-4q5h), and
# the storage signature and role bypasses (GHSA-96wh-5j83-x95c, GHSA-fgvp-cqg6-q8h2).
# PostgREST 12 and Kong 2.8 get no fixes any more.
OLDEST_SAFE = {"supabase/gotrue": (2, 199, 0), "supabase/storage-api": (1, 105, 1),
               "postgrest/postgrest": (14, 0), "kong": (3, 9, 1)}

# Values only a person can supply. generate-backend-env.sh leaves them empty.
OWNER_VALUES = {"APPLE_SECRET": "x", "SMTP_HOST": "mail", "SMTP_USER": "u", "SMTP_PASS": "p",
                "SMTP_ADMIN_EMAIL": "hello@example.com", "REVENUECAT_SECRET_API_KEY": "sk"}


def assignments(text: str) -> dict[str, str]:
    return dict(re.findall(r"^([A-Z][A-Z0-9_]*)=(.*)$", text, re.M))


def generated_env() -> dict[str, str]:
    script = REPO / "scripts/generate-backend-env.sh"
    return assignments(subprocess.run([script], check=True, capture_output=True, text=True).stdout)


def compose(path: Path, env: dict[str, str]) -> subprocess.CompletedProcess:
    with tempfile.NamedTemporaryFile("w", suffix=".env") as file:
        file.write("".join(f"{key}={value}\n" for key, value in env.items()))
        file.flush()
        return subprocess.run(
            ["docker", "compose", "--env-file", file.name, "-f", path, "config", "--format", "json"],
            capture_output=True, text=True, env={"PATH": os.environ["PATH"], "HOME": os.environ["HOME"]})


def base_image(service: dict) -> str:
    """The image a service runs, following a build to the FROM line of its target."""
    if "image" in service:
        return service["image"]
    build = service["build"]
    dockerfile = (Path(build["context"]) / build["dockerfile"]).read_text()
    stages = re.findall(r"^FROM (\S+)(?: AS (\S+))?$", dockerfile, re.M)
    names = {name: image for image, name in stages if name}
    image = names[build["target"]] if "target" in build else stages[-1][0]
    return names.get(image, image).split("@")[0]


class ComposeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.env = generated_env() | OWNER_VALUES
        cls.stacks = {}
        for path in (DEV, PROD):
            result = compose(path, cls.env)
            if result.returncode:
                raise AssertionError(f"{path.name}: {result.stderr}")
            cls.stacks[path.name] = json.loads(result.stdout)["services"]

    def each_service(self):
        for file, services in self.stacks.items():
            for name, service in services.items():
                with self.subTest(file=file, service=name):
                    yield name, service

    def test_health_checks_use_a_program_the_image_has(self):
        for name, service in self.each_service():
            available = BINARIES[base_image(service)]
            test = service.get("healthcheck", {}).get("test")
            if test is None:
                continue
            # CMD-SHELL hides a missing program until the container runs.
            self.assertEqual(test[0], "CMD", name)
            self.assertIn(test[1], available, name)
            # Alpine resolves localhost to ::1 first, where these servers do not listen.
            self.assertNotIn("localhost", " ".join(test), name)

    def test_images_are_past_the_known_security_holes(self):
        for name, service in self.each_service():
            repository, _, tag = base_image(service).partition(":")
            if oldest := OLDEST_SAFE.get(repository):
                version = tuple(int(part) for part in re.findall(r"\d+", tag))
                self.assertGreaterEqual(version, oldest, name)

    def test_the_proxy_labels_fit_coolify(self):
        """Entry points, network and resolver are the ones in Coolify's own proxy."""
        services = self.stacks[PROD.name]
        routed = {name: service["labels"] for name, service in services.items() if "labels" in service}
        self.assertEqual(set(routed), {"kong", "edge-functions"})
        for name, labels in routed.items():
            with self.subTest(service=name):
                routers = {key.rsplit(".", 1)[1]: value for key, value in labels.items() if ".routers." in key}
                self.assertEqual(routers["entrypoints"], "https")
                self.assertEqual(routers["certresolver"], "letsencrypt")
                self.assertEqual(labels["traefik.docker.network"], "coolify")
                self.assertIn("proxy", services[name]["networks"])
        network = json.loads(compose(PROD, self.env).stdout)["networks"]["proxy"]
        self.assertEqual((network["name"], network["external"]), ("coolify", True))

    def test_no_network_entry_is_empty(self):
        """Coolify before 4.7.7 drops an entry without a value, and the proxy loses the container."""
        for block in re.findall(r"^    networks:\n((?:      .*\n)+)", PROD.read_text(), re.M):
            lines = [line for line in block.splitlines() if not line.lstrip().startswith("#")]
            for line, following in zip(lines, lines[1:] + [""]):
                if re.fullmatch(r"      [\w-]+:\s*", line):
                    self.assertTrue(following.startswith("        "), block)

    def test_containers_use_names_that_only_this_stack_has(self):
        """Coolify's network has a `redis` of its own, and Docker may resolve to that one."""
        for file, services in self.stacks.items():
            own = {alias for service in services.values()
                   for alias in (service["networks"].get("supabase") or {}).get("aliases", [])}
            used = set(re.findall(r"url: http://([\w-]+):", (BACKEND / "kong.yml").read_text()))
            for service in services.values():
                for key, value in service.get("environment", {}).items():
                    if key == "PGHOST":
                        used.add(value)
                    used |= set(re.findall(r"^\w+://(?:[^@/]*@)?([\w-]+):\d+", value or ""))
            with self.subTest(file=file):
                self.assertEqual(used - {"localhost"}, own)
                self.assertEqual([name for name in own if not name.startswith("lociate-")], [])
                for name, service in services.items():
                    # An alias on the proxy's network would be ambiguous for the neighbours.
                    self.assertFalse((service["networks"].get("proxy") or {}).get("aliases"), name)

    def test_production_logs_are_capped(self):
        for name, service in self.stacks[PROD.name].items():
            self.assertIn("max-size", service.get("logging", {}).get("options", {}), name)

    def test_waiting_for_health_needs_a_health_check(self):
        for file, services in self.stacks.items():
            for name, service in services.items():
                for other, how in service.get("depends_on", {}).items():
                    with self.subTest(file=file, service=name, depends_on=other):
                        if how["condition"] == "service_healthy":
                            self.assertIn("healthcheck", services[other])
                        if how["condition"] == "service_completed_successfully":
                            self.assertEqual(services[other]["restart"], "no")

    def test_repository_files_are_built_in(self):
        for name, service in self.each_service():
            kinds = {volume["type"] for volume in service.get("volumes", [])}
            self.assertLessEqual(kinds, {"volume"}, name)

    def test_only_postgrest_uses_the_restricted_login(self):
        for name, service in self.each_service():
            uri = service.get("environment", {}).get("PGRST_DB_URI", "")
            if name == "rest":
                self.assertTrue(uri.startswith("postgres://authenticator:"))
                self.assertEqual(service["environment"]["PGRST_DB_SCHEMAS"], "public")

    def test_production_publishes_no_port(self):
        published = [name for name, service in self.stacks[PROD.name].items() if service.get("ports")]
        self.assertEqual(published, [])

    def test_development_binds_only_kong_beyond_this_machine(self):
        open_to_all = {name for name, service in self.stacks[DEV.name].items()
                       for port in service.get("ports", []) if port.get("host_ip") != "127.0.0.1"}
        self.assertEqual(open_to_all, {"kong"})

    def test_sign_in_is_protected(self):
        for file, services in self.stacks.items():
            auth = services["auth"]["environment"]
            with self.subTest(file=file):
                self.assertEqual(auth["GOTRUE_HOOK_PASSWORD_VERIFICATION_ATTEMPT_ENABLED"], "true")
                uri = auth["GOTRUE_HOOK_PASSWORD_VERIFICATION_ATTEMPT_URI"]
                self.assertEqual(uri, "pg-functions://postgres/public/hook_password_attempt")
                self.assertEqual(auth["GOTRUE_RATE_LIMIT_HEADER"], "X-Forwarded-For")
                self.assertEqual(auth["GOTRUE_PASSWORD_MIN_LENGTH"], "8")
                self.assertEqual(auth["GOTRUE_JWT_DEFAULT_GROUP_NAME"], "authenticated")
                self.assertIn("lociate://auth-callback", auth["GOTRUE_URI_ALLOW_LIST"])
        self.assertEqual(self.stacks[PROD.name]["auth"]["environment"]["GOTRUE_MAILER_AUTOCONFIRM"], "false")

    def test_production_refuses_to_start_without_a_required_value(self):
        required = set(re.findall(r"\$\{([A-Z0-9_]+):\?", PROD.read_text()))
        self.assertLessEqual({"SMTP_HOST", "SMTP_PORT", "SMTP_USER", "SMTP_PASS", "SMTP_ADMIN_EMAIL",
                              "POSTGRES_PASSWORD", "JWT_SECRET", "REVENUECAT_WEBHOOK_SECRET",
                              "REVENUECAT_SECRET_API_KEY"}, required)
        for name in sorted(required):
            with self.subTest(missing=name):
                result = compose(PROD, self.env | {name: ""})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name, result.stderr)

    def test_variables_are_documented(self):
        example = assignments((BACKEND / ".env.example").read_text())
        read = {}
        for path in (DEV, PROD):
            text = re.sub(r"^\s*#.*$", "", path.read_text(), flags=re.M)
            read[path] = set(re.findall(r"\$\{([A-Z0-9_]+)", text))
        self.assertEqual(set(example), read[DEV] | read[PROD])

        runbook = (REPO / "LAUNCH_RUNBOOK.md").read_text()
        table = runbook[runbook.index("### 8.3 "):runbook.index("### 8.4 ")]
        self.assertEqual(sorted(name for name in read[PROD] if f"`{name}`" not in table), [])


class KongTest(unittest.TestCase):
    def render(self, **env: str) -> subprocess.CompletedProcess:
        return subprocess.run(["bash", BACKEND / "kong-start.sh", "--render"], capture_output=True, text=True,
                              env={"PATH": os.environ["PATH"], "KONG_TEMPLATE": str(BACKEND / "kong.yml"), **env})

    def test_keys_come_from_the_environment(self):
        result = self.render(ANON_KEY="aaa.bbb-1.c_c", SERVICE_ROLE_KEY="ddd.eee.fff")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(re.findall(r"- key: (.*)", result.stdout), ["aaa.bbb-1.c_c", "ddd.eee.fff"])
        self.assertNotIn("${", result.stdout)

    def test_a_missing_or_malformed_key_stops_kong(self):
        for bad in ("", "${ANON_KEY}", "a b", "a\n  - username: x"):
            with self.subTest(key=bad):
                result = self.render(ANON_KEY=bad, SERVICE_ROLE_KEY="ddd.eee.fff")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")

    def test_every_plugin_and_upstream_exists(self):
        config = (BACKEND / "kong.yml").read_text()
        prod = PROD.read_text()
        aliases = re.findall(r"aliases: \[([\w-]+)\]", prod)
        enabled = set(re.search(r"KONG_PLUGINS: (\S+)", prod)[1].split(","))
        self.assertEqual(set(re.findall(r"^      - name: (\S+)\n        config:", config, re.M)), enabled)
        for host in re.findall(r"url: http://([\w-]+):", config):
            self.assertIn(host, aliases)


class RunbookTest(unittest.TestCase):
    def test_production_uses_the_production_file_and_the_runner(self):
        text = (REPO / "LAUNCH_RUNBOOK.md").read_text()
        for paragraph in re.split(r"\n\s*\n", text):
            if re.search(r"docker-compose\.yml", paragraph):
                self.assertIn("local development", paragraph)
        self.assertNotRegex(text, r"psql[^\n]*(?:-f|<)\s*\S*migrations")
        for script in re.findall(r"scripts/([\w-]+\.(?:sh|py))", text):
            self.assertTrue((REPO / "scripts" / script).exists(), script)


if __name__ == "__main__":
    unittest.main()
