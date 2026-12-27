# Lociate deployment guide

How Lociate gets from a commit to users: signing, GitHub secrets, the workflows, and how
to undo a bad release. `LAUNCH_RUNBOOK.md` covers the store listings and the server
setup; `LAUNCH_CHECKLIST.md` is the tick list for the first launch.

## Contents

1. [How a change ships](#1-how-a-change-ships)
2. [Apple signing](#2-apple-signing)
3. [Google Play signing](#3-google-play-signing)
4. [App service keys](#4-app-service-keys)
5. [Certificate pins](#5-certificate-pins)
6. [GitHub secrets](#6-github-secrets)
7. [Workflows](#7-workflows)
8. [Marketing site](#8-marketing-site)
9. [Rollback](#9-rollback)
10. [Secret rotation](#10-secret-rotation)
11. [Incidents](#11-incidents)
12. [Local setup](#12-local-setup)
13. [Troubleshooting](#13-troubleshooting)

---

## 1. How a change ships

```
claude/* or feature/* branch
      |  push: CI, Android CI, iOS CI
      v
pull request into master  (CI, Android CI, iOS CI, CodeQL)
      |  merge
      v
master -- iOS CI and CI pass --> TestFlight build (automatic)
      |
      +-- run "Release - App Store"    --> approval --> App Review --> you press Release
      +-- run "Release - Google Play"  --> chosen track, staged when production
      +-- Cloudflare Pages builds web/ --> lociate.app
      +-- redeploy in Coolify          --> api.lociate.app, edge.lociate.app
```

The default branch is `master`. Repository settings that the pipeline depends on are in
[SECURITY.md](SECURITY.md#repository-settings-the-pipeline-depends-on).

---

## 2. Apple signing

You need an Apple Developer Program membership and, for the first certificate run, a
Mac with Xcode 26 or later.

### 2.1 App IDs and App Group

In [Identifiers](https://developer.apple.com/account/resources/identifiers/list), register
the App Group `group.app.lociate.ios`, then two explicit App IDs. The widget is a separate
app as far as Apple is concerned, and a build without its App ID cannot be signed.

| App ID | Target | Capabilities |
|---|---|---|
| `app.lociate.ios` | Lociate | Push Notifications, App Groups, Sign in with Apple, Associated Domains |
| `app.lociate.ios.widget` | LociateWidget | App Groups |

Assign `group.app.lociate.ios` to both. Only `app.lociate.ios` gets a record in App Store
Connect.

### 2.2 App Store Connect API key

1. Open [Users and Access > Integrations](https://appstoreconnect.apple.com/access/integrations/api)
   and add a key named `GitHub Actions` with the **App Manager** role.
2. Download the `.p8` file. Apple offers it once.
3. Note the Key ID and the Issuer ID.

`ASC_API_KEY` holds the file **base64-encoded**, because the Fastfile reads it with
`is_key_content_base64: true`. The raw file does not work.

```bash
base64 < AuthKey_XXXXXXXXXX.p8 | tr -d '\n' | gh secret set ASC_API_KEY
```

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\Downloads\AuthKey_XXXXXXXXXX.p8")) |
  gh secret set ASC_API_KEY
```

### 2.3 fastlane match

match keeps the encrypted distribution certificate and profiles in a private repository.

1. Create the repository, for example `gh repo create dj-pearson/lociate-certificates --private`.
2. Create a fine-grained personal access token that can read and write its contents.
3. Encode it as `user:token`: `printf '%s' 'dj-pearson:<token>' | base64`. That value is
   `MATCH_GIT_BASIC_AUTHORIZATION`.
4. On the Mac, create the certificate and **both** profiles:

```bash
cd Lociate
export BUNDLE_GEMFILE="$PWD/fastlane/Gemfile"
export MATCH_GIT_URL=https://github.com/dj-pearson/lociate-certificates.git
export FASTLANE_TEAM_ID=<team id>
bundle install
bundle exec fastlane create_certificates
```

match asks for a passphrase on the first run; that is `MATCH_PASSWORD`. Run the same lane
again after adding a capability to either App ID, since the profiles have to be reissued.
CI only ever reads the repository.

---

## 3. Google Play signing

### 3.1 Upload key

```bash
keytool -genkeypair -v -keystore upload-keystore.jks -alias upload \
  -keyalg RSA -keysize 2048 -validity 10000
base64 < upload-keystore.jks | tr -d '\n' | gh secret set ANDROID_KEYSTORE_BASE64
gh secret set ANDROID_KEYSTORE_PASSWORD
gh secret set ANDROID_KEY_ALIAS --body upload
gh secret set ANDROID_KEY_PASSWORD
```

Keep the keystore and its passwords in the password manager as well. Enroll in Play App
Signing, so a lost upload key can be reset by Google.

Gradle reads `KEYSTORE_FILE` (default `android/app/upload-keystore.jks`),
`KEYSTORE_PASSWORD`, `KEY_ALIAS` and `KEY_PASSWORD` from `android/local.properties` or the
environment. A release build without them fails; `-PallowUnsignedRelease` is there for a
local R8 check.

### 3.2 Service account for GitHub

This account only releases. RevenueCat needs a second one with other rights, or Google
refunds every Android purchase after three days: section 5 of
[android/PLAY_CONSOLE.md](android/PLAY_CONSOLE.md), which also has everything else to set up
in Play Console.

Create a service account in Google Cloud, invite it in Play Console under Users and
permissions with release rights for this app only, and store its JSON key as
`GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` (raw JSON, not base64). Google requires the very first
bundle of a new app to be uploaded by hand in Play Console; the workflow can do every one
after it. Download that bundle from the `release-aab` artifact of a workflow run.

### 3.3 Firebase

Register `app.lociate.android` in Firebase and download `google-services.json`. For local
builds it goes in `android/app/`, which is the only place Gradle looks. For CI:

```bash
base64 < google-services.json | tr -d '\n' | gh secret set GOOGLE_SERVICES_JSON
```

---

## 4. App service keys

| Service | Where | Secret |
|---|---|---|
| Supabase | `ANON_KEY` in the Coolify environment | `SUPABASE_URL`, `SUPABASE_ANON_KEY` |
| RevenueCat | Project > API keys: the public Apple key (`appl_`) and the public Google key (`goog_`) | `REVENUECAT_API_KEY`, `REVENUECAT_ANDROID_API_KEY` |
| TelemetryDeck | App > Settings, the app ID | `TELEMETRYDECK_APP_ID` |
| Google Maps | Cloud Console, restricted to `app.lociate.android` and every Play signing SHA-1, which Google shows with the first bundle | `MAPS_API_KEY` |
| Sentry | Project > Client keys | `SENTRY_DSN` |

These all end up inside the apps, where anyone can read them. Never put the Supabase
service role key, the RevenueCat secret key or any `.p8` file in this list.

---

## 5. Certificate pins

The apps refuse to talk to `api.lociate.app` unless its certificate chain contains a
pinned key. Pin an **intermediate or root** key. Let's Encrypt replaces the leaf every 60
to 90 days, and a pinned leaf would lock out every installed copy of the app.

Print the pin of each certificate the server sends, leaf first:

```bash
HOST=api.lociate.app
openssl s_client -connect "$HOST:443" -servername "$HOST" -showcerts </dev/null 2>/dev/null |
  awk '/BEGIN CERT/{n++} n{print > ("chain-" n ".pem")}'
for cert in chain-*.pem; do
  openssl x509 -in "$cert" -noout -subject
  openssl x509 -in "$cert" -pubkey -noout | openssl pkey -pubin -outform der |
    openssl dgst -sha256 -binary | base64
done
```

Use the second value for `CERT_PIN_HASH`. Let's Encrypt can switch intermediates at any
renewal, and then only the backup pin, a root, keeps the apps connected. So set both. The backup defaults to ISRG Root X1
(`C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M=`) on both platforms. An empty `CERT_PIN_HASH` turns pinning off, and
the release workflows refuse to build without it.

---

## 6. GitHub secrets

Settings > Secrets and variables > Actions, or `gh secret set NAME`. This is the only full
list. CI compares it with the workflow files, so update it in the same commit.

<!-- ci-secrets:start -->
| Secret | Required | Read by | Value |
|---|---|---|---|
| `SUPABASE_URL` | yes | ios-ci.yml, testflight.yml, release.yml, android-ci.yml, android-release.yml | `https://api.lociate.app` |
| `SUPABASE_ANON_KEY` | yes | ios-ci.yml, testflight.yml, release.yml, android-ci.yml, android-release.yml | [Section 4](#4-app-service-keys) |
| `CERT_PIN_HASH` | for releases | ios-ci.yml, testflight.yml, release.yml, android-ci.yml, android-release.yml | [Section 5](#5-certificate-pins) |
| `CERT_BACKUP_PIN_HASH` | recommended | ios-ci.yml, testflight.yml, release.yml, android-ci.yml, android-release.yml | [Section 5](#5-certificate-pins) |
| `SENTRY_DSN` | no; empty means no crash reports | testflight.yml, release.yml, android-release.yml | [Section 4](#4-app-service-keys) |
| `REVENUECAT_API_KEY` | yes | ios-ci.yml, testflight.yml, release.yml | Apple key, `appl_` |
| `TELEMETRYDECK_APP_ID` | yes | ios-ci.yml, testflight.yml, release.yml | UUID |
| `APPLE_TEAM_ID` | yes | testflight.yml, release.yml | 10 characters, Membership details |
| `ASC_KEY_ID` | yes | testflight.yml, release.yml | [Section 2.2](#22-app-store-connect-api-key) |
| `ASC_ISSUER_ID` | yes | testflight.yml, release.yml | [Section 2.2](#22-app-store-connect-api-key) |
| `ASC_API_KEY` | yes | testflight.yml, release.yml | The `.p8` file, base64-encoded |
| `MATCH_GIT_URL` | yes | testflight.yml, release.yml | [Section 2.3](#23-fastlane-match) |
| `MATCH_PASSWORD` | yes | testflight.yml, release.yml | [Section 2.3](#23-fastlane-match) |
| `MATCH_GIT_BASIC_AUTHORIZATION` | yes | testflight.yml, release.yml | Base64 of `user:token` |
| `APP_REVIEW_DEMO_PASSWORD` | yes | release.yml | Password of the account in `Lociate/fastlane/metadata/review_information/demo_user.txt` |
| `SLACK_WEBHOOK_URL` | no | testflight.yml, release.yml | Incoming webhook |
| `MAPS_API_KEY` | yes | android-ci.yml, android-release.yml | [Section 4](#4-app-service-keys) |
| `REVENUECAT_ANDROID_API_KEY` | yes | android-ci.yml, android-release.yml | Google key, `goog_` |
| `ANDROID_KEYSTORE_BASE64` | yes | android-release.yml | [Section 3.1](#31-upload-key) |
| `ANDROID_KEYSTORE_PASSWORD` | yes | android-release.yml | [Section 3.1](#31-upload-key) |
| `ANDROID_KEY_ALIAS` | yes | android-release.yml | [Section 3.1](#31-upload-key) |
| `ANDROID_KEY_PASSWORD` | yes | android-release.yml | [Section 3.1](#31-upload-key) |
| `GOOGLE_SERVICES_JSON` | yes | android-release.yml | The file, base64-encoded |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | yes | android-release.yml | Raw JSON, [section 3.2](#32-service-account-for-github) |
<!-- ci-secrets:end -->

One repository **variable** goes with them: `RUNNER_MACOS`, the label of the self-hosted
Mac that checks `master`. While it is unset the iOS checks skip on `master`, and with them
every automatic TestFlight build. Branches and pull requests use GitHub's hosted Macs.

CI builds that cannot read a secret (a fork's pull request) use inert placeholders.
Server-side secrets belong in Coolify; see `LAUNCH_RUNBOOK.md` §8.3.

---

## 7. Workflows

| File | Runs on | Machine | Does |
|---|---|---|---|
| `ci.yml` | pushes to master, `claude/*`, `feature/*`; pull requests | GitHub Linux | Workflow and doc checks, project generation, edge tests, RLS suite, site build, secret scan |
| `android-ci.yml` | the same (pushes only when Android files change) | GitHub Linux | ktlint, lint, unit tests, minified signed bundle, emulator tests |
| `ios-ci.yml` | pushes to master, `claude/*`, `feature/*`; pull requests; by hand | the self-hosted Mac for master, GitHub macOS otherwise | SwiftLint, simulator build, unit tests |
| `codeql.yml` | master, pull requests, weekly | GitHub Linux | CodeQL for TypeScript, Kotlin and the workflows |
| `testflight.yml` | iOS CI succeeding on master; `v1.2.3-beta4` tags; by hand | GitHub macOS | TestFlight upload |
| `release.yml` | by hand | GitHub macOS | App Store submission and GitHub release |
| `android-release.yml` | by hand | GitHub Linux | Play upload |

### 7.1 TestFlight

`testflight.yml` waits until both `ci.yml` and `ios-ci.yml` have passed for the exact
commit, then archives with an Xcode that has the iOS 26 SDK. The build number is the
newest one in App Store Connect plus one. The marketing version comes from the tag, from
the input, or from `MARKETING_VERSION` in `scripts/generate-xcodeproj.py`. Raise that
value after a version goes live: Apple accepts no more builds for a released version.

### 7.2 App Store

Run **Release - App Store** from master with the version and the release notes. It waits
for a reviewer of the `production` environment, submits for review, and stops there. After
approval, press **Release this version** in App Store Connect. Updates then reach users
over seven days. Tick `first_release` for the very first version, because Apple has no
phased release and no release notes for it.

### 7.3 Google Play

Run **Release - Google Play** with a version and a track. The unit tests run first, the
bundle's signature is checked before the upload, and the R8 mapping goes up with it.
`production` waits for approval and starts at `user_fraction` (10% unless you change it);
raise it in Play Console. The first production release has to go to everyone, so give it
`user_fraction` 1.

---

## 8. Marketing site

`web/` deploys through the Cloudflare Pages Git integration. `web/wrangler.toml` holds the
project settings and the build variables, under `[vars]`. Pages takes them from that file and
from nowhere else: with the file in place, the variables in the dashboard can't be edited. All
of them are public values.

| Variable | Needed | Value |
|---|---|---|
| `APPLE_TEAM_ID` | yes | 10 characters, Membership details |
| `ANDROID_SHA256_CERT_FP` | yes | The **Play App Signing** SHA-256 fingerprints, all that Play lists (three for a new app), with commas between them |
| `PUBLIC_APP_STORE_ID` | once the iPhone app is live | The digits in the App Store address |
| `PUBLIC_PLAY_STORE_URL` | once the Android app is live | The full Play address |

The build stops while either of the first two is empty: without them universal links and App
Links break without any error on the phone. Until one of the last two is set, the site says
that Lociate isn't in either store.

Both apps claim links on `lociate.app` and `www.lociate.app`, so attach both domains to the
Pages project and don't redirect one to the other. After the first deploy, check the two
association files on each. They must be `application/json` and answer 200 without a redirect:

```bash
for host in lociate.app www.lociate.app; do
  curl -sI "https://$host/.well-known/apple-app-site-association"
  curl -sI "https://$host/.well-known/assetlinks.json"
done
```

The build also writes `/.well-known/security.txt` with an expiry 360 days ahead. Deploy the
site at least once a year, or that file expires.

---

## 9. Rollback

Stop the spread first, then fix forward. Note the time and the version in the incident
log before you touch anything.

### 9.1 iOS

An installed version cannot be recalled. App Store Connect > the version > **Pause Phased
Release** holds an update for up to 30 days in total; people who already have it keep it,
and anyone can still fetch it by hand. If it was not released yet, reject the binary or
leave the release button alone. Then submit a fixed build with a higher version and ask
for an expedited review. To stop new downloads altogether, remove the app from sale under
Pricing and Availability.

### 9.2 Android

Play Console > Production > the release > **Halt rollout**. Nobody new gets it. A halted
version can be resumed but not replaced by an older one, because Play only accepts a
higher version code. To go back, run **Release - Google Play** from a revert commit. A
release at 100% cannot be halted this way, which is why production starts staged.

### 9.3 Backend and edge functions

1. In Coolify, open the resource > Deployments and redeploy the last good commit.
2. `curl -s https://edge.lociate.app/api/health` must return 200.

A commit from before December 2026 also brings back older images of GoTrue, Storage,
PostgREST and Kong with known security holes. Take the image tags of the newest commit with it.

Code rolls back; the database does not. Migrations only go forward, so an old build must
be able to run on the new schema. If a migration itself did the damage, write the next
numbered migration to correct it. Restore a backup only for lost or corrupted data, since
it also drops every note synced after the backup. `LAUNCH_RUNBOOK.md` §8.8 has the steps.

### 9.4 Web

Cloudflare > Workers & Pages > the project > Deployments > the last good one >
**Rollback to this deployment**. It takes effect within seconds. Revert the commit too, or
the next push brings the problem back.

---

## 10. Secret rotation

| Secret | When | How |
|---|---|---|
| `APPLE_SECRET` (Coolify) | every 5 months; Apple rejects it after 6 | `LAUNCH_RUNBOOK.md` §7, then redeploy. Signing in keeps working with an expired one, but deleting an account no longer revokes its Apple grant |
| `CERT_PIN_HASH`, `CERT_BACKUP_PIN_HASH` | before the server's CA or intermediate changes | See below |
| `ASC_API_KEY`, `MATCH_GIT_BASIC_AUTHORIZATION` | yearly, or when someone leaves | Create the new one, update the secret, run TestFlight by hand, revoke the old one |
| `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` | yearly | Add a key to the service account, update the secret, delete the old key |
| RevenueCat's Google service account | yearly | Add a key to that account, upload it in RevenueCat, wait for **Valid credentials**, delete the old key |
| Backup key (`BACKUP_AGE_RECIPIENT`) | if the private key is exposed | `age-keygen` for a new pair, set the public key, redeploy. Keep the old private key for 28 days; the older backups need it |
| Upload keystore | only if exposed or lost | Play Console > App integrity > Request upload key reset |
| `REVENUECAT_WEBHOOK_SECRET` (Coolify) | if exposed | Set the same value in Coolify and in the RevenueCat webhook, back to back. RevenueCat retries what failed in between |
| `REVENUECAT_SECRET_API_KEY` (Coolify) | if exposed, or when someone leaves | Make a new V1 secret key in RevenueCat, set it, redeploy, then revoke the old one |
| `JWT_SECRET` (Coolify) | if exposed | Issue new `ANON_KEY` and `SERVICE_ROLE_KEY` with it. This signs everyone out **and** breaks every installed app until it updates, because the anon key is built in |

**Pins.** An installed app knows only the two pins it was built with. Ship a release whose
backup pin is the *new* key, wait until most people have it, and only then change the
certificate chain. The next release makes the new key the primary.

If a secret was committed, replace it first. Deleting the commit does not help, since the
repository is public and copies exist.

---

## 11. Incidents

1. **Look.** `https://edge.lociate.app/api/health` returns 503 when a dependency is down.
   Send `Authorization: Bearer <INTERNAL_JOB_TOKEN>` to see which one, or read the sidecar's
   log. Then Sentry, then the other Coolify logs; users can give you the `X-Request-Id` of a
   failed request.
2. **Contain.** Use [section 9](#9-rollback). Recording works offline, so an outage delays
   sync and loses nothing on the phone.
3. **If data was exposed,** keep the logs, rotate the affected secrets
   ([section 10](#10-secret-rotation)), and write down who was affected and since when. The
   GDPR gives you 72 hours from the moment you know to tell the regulator.
4. **Afterwards,** write a short note with the timeline, the cause, and the test or check
   that would have caught it. Add that check.

---

## 12. Local setup

```bash
git clone https://github.com/dj-pearson/Loci.git
cd Loci
cp Lociate/Configuration/BuildSecrets.swift.example Lociate/Configuration/BuildSecrets.swift
cp android/local.properties.example android/local.properties
```

Fill in both files. Git ignores them. `README.md` has the build commands.

---

## 13. Troubleshooting

**"No signing certificate" or "No profiles for app.lociate.ios.widget".** The widget
profile was never created. Run `bundle exec fastlane create_certificates` on a Mac.

**"Could not create another distribution certificate".** The account is at Apple's limit.
Revoke an unused one in the developer portal and run the lane again.

**TestFlight never starts.** iOS CI did not succeed for that master commit. If its jobs
are grey, `RUNNER_MACOS` is unset or the Mac is offline.

**"The iOS SDK on this runner is ...".** GitHub's image has no Xcode with the required
SDK. Change `runs-on` in `testflight.yml` and `release.yml` to a newer macOS image.

**Play: "Version code has already been used".** The workflow uses its run number, and
re-running a job keeps the number. Start a new run.

**ktlint fails in a file you barely touched.** Old findings are frozen in
`android/app/config/ktlint/baseline.xml` by line number, so they come back when lines
move. Fix them with `./gradlew ktlintFormat`, or run `./gradlew ktlintGenerateBaseline`.

**Every request fails with a TLS error in a release build.** The pins do not match the
chain the server sends. Compare them using [section 5](#5-certificate-pins).
