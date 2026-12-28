#!/usr/bin/env python3
"""Boots docker-compose.prod.yml for real and uses it the way the apps do.

    python3 backend/tests/stack/stack_test.py          # needs Docker; about 5 minutes
    KEEP=1 python3 backend/tests/stack/stack_test.py   # leave it running afterwards

US-248 to US-251. The SQL suite runs against stand-ins for GoTrue and storage-api, so
only this shows that the images start, that the keys work, that mail links open the app,
and that a backup brings back an account and its recording after the originals are gone.

Everything runs under its own project name with generated secrets and is removed at the
end. Set EXTRA_COMPOSE to one more override file if the build needs one, for example for
a proxy's certificate.
"""

from __future__ import annotations

import base64
import json
import os
import re
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
KONG = "http://127.0.0.1:18000"
EDGE = "http://127.0.0.1:18100"
MAIL = "http://127.0.0.1:18025"
# Docker looks a name up in the container's networks in alphabetical order, so this has to
# sort after `coolify`, as most of the ids do that Coolify uses for project names.
PROJECT = "lociate-stack-test"
AUDIO = b"\x00\x00\x00\x18ftypM4A " + os.urandom(4096)


PROXY = "https://127.0.0.1:18443"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


# Local addresses only, so any proxy in the environment is ignored, and the certificate the
# test's Traefik made for itself is accepted.
opener = urllib.request.build_opener(
    urllib.request.ProxyHandler({}), NoRedirect,
    urllib.request.HTTPSHandler(context=ssl._create_unverified_context()))


def http(method: str, url: str, body=None, headers=None):
    """Returns status, headers and the body, decoded when it is JSON."""
    headers = dict(headers or {})
    if body is not None and not isinstance(body, bytes):
        body = json.dumps(body).encode()
        headers.setdefault("Content-Type", "application/json")
    request = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        response = opener.open(request, timeout=30)
    except urllib.error.HTTPError as error:
        response = error
    data = response.read()
    if "json" in response.headers.get("Content-Type", ""):
        data = json.loads(data or b"null")
    return response.status, response.headers, data


def check(condition: bool, label: str, detail=None) -> None:
    if not condition:
        raise AssertionError(f"{label}: {detail}")
    print(f"  ok: {label}", flush=True)


class Stack:
    def __init__(self, directory: Path):
        self.env_file = directory / "test.env"
        self.command = ["docker", "compose", "--project-name", PROJECT,
                        "--env-file", str(self.env_file),
                        "-f", str(REPO / "backend/docker-compose.prod.yml"),
                        "-f", str(REPO / "backend/tests/stack/compose.yml")]
        if extra := os.environ.get("EXTRA_COMPOSE"):
            self.command += ["-f", extra]
        self.env: dict[str, str] = {}

    def write_env(self, **values: str) -> None:
        if not self.env:
            text = subprocess.run([REPO / "scripts/generate-backend-env.sh"], check=True,
                                  capture_output=True, text=True).stdout
            self.env = dict(re.findall(r"^([A-Z][A-Z0-9_]*)=(.*)$", text, re.M))
        self.env.update(values)
        self.env_file.write_text("".join(f"{k}={v}\n" for k, v in self.env.items()))

    def run(self, *args: str, stdin: str | None = None, ok: bool = True) -> str:
        result = subprocess.run([*self.command, *args], input=stdin or "", text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if ok and result.returncode:
            raise AssertionError(f"compose {' '.join(args)} exited {result.returncode}:\n{result.stdout}")
        return result.stdout

    def sql(self, statement: str, database: str = "lociate") -> str:
        return self.run("exec", "-T", "postgres", "psql", "-U", "postgres", "-d", database,
                        "-qtAX", "-v", "ON_ERROR_STOP=1", "-c", statement).strip()


def fake_apple_secret() -> str:
    """A JWT-shaped secret that expires in 90 days. The sidecar's health check
    reads only its expiry; nothing here talks to Apple."""
    def part(value: dict) -> str:
        return base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")
    return f"{part({'alg': 'ES256'})}.{part({'exp': int(time.time()) + 90 * 86400})}.unsigned"


def main() -> None:
    with tempfile.TemporaryDirectory() as directory:
        stack = Stack(Path(directory))
        stack.write_env(API_EXTERNAL_URL=KONG, APPLE_SECRET=fake_apple_secret(),
                        REVENUECAT_SECRET_API_KEY="not-used-here", SMTP_HOST="mail",
                        SMTP_PORT="1025", SMTP_USER="test", SMTP_PASS="test",
                        SMTP_ADMIN_EMAIL="hello@example.com",
                        BACKUP_S3_ENDPOINT="http://s3:9000", BACKUP_S3_ACCESS_KEY_ID="test",
                        BACKUP_S3_SECRET_ACCESS_KEY="testsecret", BACKUP_REMOTE="offsite:bucket/lociate")
        networks = subprocess.run(["docker", "network", "ls", "--format", "{{.Name}}"], check=True,
                                  capture_output=True, text=True).stdout.split()
        made_network = "coolify" not in networks
        if made_network:
            subprocess.run(["docker", "network", "create", "coolify"], check=True, capture_output=True)
        try:
            exercise(stack)
            print("The production stack works.")
        except BaseException:
            print(stack.run("ps", "--all", ok=False), file=sys.stderr)
            print(stack.run("logs", "--tail", "60", ok=False), file=sys.stderr)
            raise
        finally:
            if not os.environ.get("KEEP"):
                stack.run("down", "--volumes", "--remove-orphans", ok=False)
                if made_network:
                    subprocess.run(["docker", "network", "rm", "coolify"], capture_output=True)


def mail_link(address: str, after: set[str]) -> str:
    """The link in the newest message to `address` that is not in `after`."""
    query = urllib.parse.urlencode({"query": f"to:{address}"})
    for _ in range(30):
        messages = http("GET", f"{MAIL}/api/v1/search?{query}")[2]["messages"]
        for message in messages:
            if message["ID"] not in after:
                after.add(message["ID"])
                body = http("GET", f"{MAIL}/api/v1/message/{message['ID']}")[2]["HTML"]
                return re.search(r'href="([^"]+)"', body)[1].replace("&amp;", "&")
        time.sleep(1)
    raise AssertionError(f"no email to {address}")


def exercise(stack: Stack) -> None:
    print("==> Building and starting", flush=True)
    stack.run("build")
    keys = stack.run("run", "--rm", "--no-deps", "-T", "--entrypoint", "age-keygen", "backup")
    private_key = re.search(r"AGE-SECRET-KEY-\w+", keys)[0]
    stack.write_env(BACKUP_AGE_RECIPIENT=re.search(r"public key: (age1\w+)", keys)[1])
    stack.run("up", "--detach", "--wait", "--wait-timeout", "300")
    check("Applied" in stack.run("logs", "migrate"), "migrate applied the migrations")

    anon = {"apikey": stack.env["ANON_KEY"]}
    email, password = "pat@example.com", "Correct-Horse-7"
    seen: set[str] = set()

    print("==> Kong and the API roles")
    loci = f"{KONG}/rest/v1/loci?select=id"
    check(http("GET", loci)[0] == 401, "a request without a key is refused")
    check(http("GET", loci, headers={"apikey": "${ANON_KEY}"})[0] == 401, "so is the placeholder")
    status, _, body = http("GET", loci, headers=anon)
    check(isinstance(body, dict) and body.get("code") == "42501", "the anon key gets through, and anon has no table access",
          (status, body))
    status, _, body = http("GET", f"{EDGE}/api/health",
                           headers={"Authorization": f"Bearer {stack.env['INTERNAL_JOB_TOKEN']}"})
    check(status == 200, "the sidecar reaches every dependency", (status, body))
    check(stack.sql("SELECT string_agg(tablename, ',') FROM pg_tables WHERE schemaname = 'public' "
                    "AND NOT rowsecurity AND tablename <> 'spatial_ref_sys'") == "",
          "row security is on for every table")

    print("==> The two hostnames, through Coolify's proxy")
    api, edge = {"Host": stack.env["KONG_DOMAIN"]}, {"Host": stack.env["EDGE_DOMAIN"]}
    for _ in range(30):  # Traefik adds a container once its health check has passed.
        status, _, body = http("GET", f"{PROXY}/rest/v1/loci?select=id", headers={**api, **anon})
        if status != 404:
            break
        time.sleep(1)
    check(isinstance(body, dict) and body.get("code") == "42501", "the API host reaches Kong", (status, body))
    status, _, body = http("GET", f"{PROXY}/api/health", headers=edge)
    check(status == 200, "the edge host reaches the sidecar, and its health is 200", (status, body))
    first = stack.run("exec", "-T", "edge-functions", "getent", "hosts", "redis").split()[0]
    neighbour = stack.run("exec", "-T", "coolify-redis", "hostname", "-i").split()
    check(first in neighbour, "although plain `redis` is Coolify's there", (first, neighbour))
    check(http("POST", f"{PROXY}/api/webhook/revenuecat", {}, edge)[0] == 401, "and its webhook")
    check(http("POST", f"{PROXY}/api/account/delete", {}, edge)[0] == 404, "and nothing else there")

    print("==> Sign-up, by email")
    callback = urllib.parse.urlencode({"redirect_to": "lociate://auth-callback"})
    status, _, body = http("POST", f"{KONG}/auth/v1/signup?{callback}",
                           {"email": email, "password": password, "data": {"display_name": "Pat"}},
                           {**anon, "X-Forwarded-Host": "elsewhere.example", "X-Forwarded-Proto": "https"})
    check(status == 200 and "access_token" not in body, "sign-up waits for confirmation", (status, body))

    def sign_in(secret: str):
        return http("POST", f"{KONG}/auth/v1/token?grant_type=password",
                    {"email": email, "password": secret}, anon)

    check(sign_in(password)[0] == 400, "an unconfirmed address cannot sign in")
    link = mail_link(email, seen)
    check(link.startswith(f"{KONG}/auth/v1/verify?"), "the link uses API_EXTERNAL_URL, whatever the request says", link)
    status, headers, _ = http("GET", link)
    check(status == 303 and headers["Location"].startswith("lociate://auth-callback#"),
          "the link opens the app", (status, headers.get("Location")))
    status, _, body = sign_in(password)
    check(status == 200, "a confirmed address can sign in", (status, body))
    user = {**anon, "Authorization": f"Bearer {body['access_token']}"}

    print("==> A note with a recording")
    auth_id = body["user"]["id"]
    status, _, body = http("GET", f"{KONG}/rest/v1/users?select=id,display_name", headers=user)
    check(status == 200 and [row["display_name"] for row in body] == ["Pat"], "the profile exists", body)
    user_id = body[0]["id"]
    locus_id = "0b9c2a9e-6f0e-4a57-9a53-0d1f3f1d2c11"
    audio_path = f"{user_id}/{locus_id}.m4a"
    status, _, body = http(
        "POST", f"{KONG}/rest/v1/loci?on_conflict=id",
        {"id": locus_id, "user_id": user_id, "location": "SRID=4326;POINT(-122.4 37.7)",
         "transcription": "Milk", "category": "shopping", "audio_url": audio_path},
        {**user, "Prefer": "resolution=merge-duplicates,return=representation"})
    check(status == 201 and body[0]["latitude"] == 37.7, "a note can be pushed", (status, body))
    object_url = f"{KONG}/storage/v1/object/loci-audio/{audio_path}"
    status, _, body = http("POST", object_url, AUDIO, {**user, "Content-Type": "audio/mp4"})
    check(status == 200, "its recording can be uploaded", (status, body))

    def recording_is_there(headers) -> None:
        status, received, body = http("GET", object_url, headers=headers)
        check(status == 200 and body == AUDIO, "the recording downloads unchanged", (status, body))
        check(received["Content-Type"] == "audio/mp4", "with its content type", received["Content-Type"])

    recording_is_there(user)

    print("==> The sidecar")
    status, _, body = http("POST", f"{KONG}/functions/v1/api/household/invite/validate",
                           {"code": "ABCDEF"}, user)
    check(status == 404 and body["error"] == "invalid_code", "it answers through Kong", (status, body))
    status, _, body = http(
        "POST", f"{EDGE}/api/webhook/revenuecat",
        {"api_version": "1.0", "event": {
            "id": "evt-1", "type": "INITIAL_PURCHASE", "app_user_id": auth_id,
            "original_app_user_id": auth_id, "aliases": [], "entitlement_ids": ["premium"],
            "event_timestamp_ms": int(time.time() * 1000)}},
        {"Authorization": stack.env["REVENUECAT_WEBHOOK_SECRET"]})
    check(body == {"status": "applied"}, "a purchase event is applied", (status, body))
    check(stack.sql("SELECT subscription_tier FROM users") == "premium", "and sets the tier")

    status, _, body = http("POST", f"{KONG}/functions/v1/api/subscription/refresh", None, user)
    check(status == 503 and body["error"] == "store_unavailable", "a plan is kept when RevenueCat can't be asked",
          (status, body))
    status, _, body = http("POST", f"{KONG}/rest/v1/rpc/register_push_token",
                           {"p_platform": "ios", "p_token": "phone-1"}, user)
    check(status == 204, "a phone can register for push", (status, body))

    print("==> Password reset")
    status, _, body = http("POST", f"{KONG}/auth/v1/recover?{callback}", {"email": email}, anon)
    if status == 429:  # One email a minute to the same address.
        time.sleep(61)
        status, _, body = http("POST", f"{KONG}/auth/v1/recover?{callback}", {"email": email}, anon)
    check(status == 200, "a reset can be requested", (status, body))
    location = http("GET", mail_link(email, seen))[1]["Location"]
    fragment = urllib.parse.parse_qs(urllib.parse.urlsplit(location).fragment)
    check(location.startswith("lociate://auth-callback#") and fragment["type"] == ["recovery"],
          "the reset link opens the app", location.split("#")[0])
    session = {**anon, "Authorization": f"Bearer {fragment['access_token'][0]}"}
    check(http("PUT", f"{KONG}/auth/v1/user", {"password": "short7!"}, session)[0] == 422,
          "a 7 character password is refused")
    password = "Another-Horse-8"
    check(http("PUT", f"{KONG}/auth/v1/user", {"password": password}, session)[0] == 200,
          "a new password can be set")
    check(sign_in(password)[0] == 200, "and works")

    print("==> Lockout")
    for _ in range(10):
        sign_in("wrong-password-1")
    check(sign_in(password)[0] == 400, "10 wrong passwords lock the account")
    stack.sql("UPDATE login_attempts SET attempted_at = attempted_at - interval '15 minutes'")
    check(sign_in(password)[0] == 200, "for 15 minutes")
    check(stack.sql("SELECT count(*) FROM login_attempts") == "0", "and a success clears the count")

    print("==> Backup, disaster, restore")
    stored = stack.run("exec", "-T", "backup", "bash", "backup.sh")
    good = re.search(r"stored (\S+)", stored)[1]
    check("this backup can be restored" in stack.run(
        "exec", "-T", "backup", "bash", "restore.sh", "--check", stdin=private_key), "the backup restores")
    before = stack.sql("SELECT count(*) FROM auth.users") + stack.sql("SELECT count(*) FROM loci")
    # The database and the recordings are lost, and the stack starts again from nothing.
    stack.run("rm", "--stop", "--force", "postgres", "auth", "rest", "storage", "edge-functions", "backup")
    for volume in ("postgres_data", "storage_data"):
        subprocess.run(["docker", "volume", "rm", f"{PROJECT}_{volume}"], check=True, capture_output=True)
    stack.run("up", "--detach", "--wait", "--wait-timeout", "300")
    status, _, body = sign_in(password)
    check(status == 400, "Kong finds the new containers, and the account is gone", (status, body))

    # The steps of LAUNCH_RUNBOOK.md section 8.8.
    print("  " + stack.run("exec", "-T", "backup", "bash", "restore.sh", "--db", "lociate_restored",
                           "--storage-dir", "/var/lib/storage", "--name", good,
                           stdin=private_key).strip().replace("\n", "\n  "))
    services = ("auth", "rest", "storage", "edge-functions")
    stack.run("stop", *services)
    stack.sql("ALTER DATABASE lociate RENAME TO lociate_old", "postgres")
    stack.sql("ALTER DATABASE lociate_restored RENAME TO lociate", "postgres")
    stack.run("up", "--detach", "--wait", "--wait-timeout", "300")
    check("Up to date" in stack.run("logs", "migrate"), "the restored ledger is current")
    after = stack.sql("SELECT count(*) FROM auth.users") + stack.sql("SELECT count(*) FROM loci")
    check(before == after and before == "11", "accounts and notes are back", (before, after))
    status, _, body = sign_in(password)
    check(status == 200, "the person can sign in with the same password", (status, body))
    user = {**anon, "Authorization": f"Bearer {body['access_token']}"}
    status, _, body = http("GET", f"{KONG}/rest/v1/loci?select=transcription", headers=user)
    check(body == [{"transcription": "Milk"}], "and read the note", (status, body))
    recording_is_there(user)

    print("==> The development seed")
    stack.run("exec", "-T", "-e", f"PGOPTIONS=-c seed.password={password}", "postgres", "psql", "-U",
              "postgres", "-d", "lociate", "-v", "ON_ERROR_STOP=1", stdin=(REPO / "backend/seed.sql").read_text())
    status, _, body = http("POST", f"{KONG}/auth/v1/token?grant_type=password",
                           {"email": "alice@example.com", "password": password}, anon)
    check(status == 200, "GoTrue accepts a seeded account", (status, body))

    print("==> Deleting the account")
    status, _, body = http("POST", f"{KONG}/functions/v1/api/account/delete", None, user)
    check(status == 200, "the account can be deleted", (status, body))
    check(http("GET", object_url, headers=user)[0] in (400, 404), "its recording is gone")
    left = stack.sql(f"""
        SELECT string_agg(format('%s.%s', table_schema, table_name), ', ')
        FROM information_schema.tables
        WHERE table_schema IN ('auth', 'public', 'storage') AND table_type = 'BASE TABLE'
          AND (xpath('/row/n/text()', query_to_xml(format(
              'SELECT count(*) AS n FROM %I.%I t WHERE t::text ILIKE %L OR t::text LIKE %L',
              table_schema, table_name, '%{email}%', '%{auth_id}%'), false, true, '')))[1]::text <> '0'""")
    check(left == "", "and no table mentions the address or the account", left)


if __name__ == "__main__":
    main()
