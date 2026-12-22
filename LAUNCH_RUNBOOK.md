# Lociate — Launch Runbook

How to take Lociate from an empty Apple Developer account and a fresh VPS to a submission
in both stores. This document covers the store listings, the subscription products and the
server. `DEPLOYMENT.md` covers signing, certificate pins, GitHub secrets, the workflows,
rollback and rotation, so those are linked from here and not repeated.

---

## Table of Contents

1. [Prerequisites & Accounts to Create](#1-prerequisites--accounts-to-create)
2. [Apple Developer Portal](#2-apple-developer-portal)
3. [App Store Connect — App Record & Metadata](#3-app-store-connect--app-record--metadata)
4. [App Store Connect — Subscriptions (In-App Purchases)](#4-app-store-connect--subscriptions-in-app-purchases)
5. [RevenueCat Dashboard](#5-revenuecat-dashboard)
6. [TelemetryDeck](#6-telemetrydeck)
7. [Sign in with Apple — Backend Credentials](#7-sign-in-with-apple--backend-credentials)
8. [Self-Hosted Supabase on Coolify](#8-self-hosted-supabase-on-coolify)
9. [Edge Functions Sidecar on Coolify](#9-edge-functions-sidecar-on-coolify)
10. [GitHub Actions secrets](#10-github-actions-secrets)
11. [Final Pre-Submission Checklist](#11-final-pre-submission-checklist)
12. [Appendix A — Store listing copy](#appendix-a--store-listing-copy)
13. [Appendix B — Subscription Localized Metadata](#appendix-b--subscription-localized-metadata)
14. [Appendix C — Privacy Questionnaire Answers](#appendix-c--privacy-questionnaire-answers)

---

## 1. Prerequisites & Accounts to Create

Create these accounts before touching anything else. Free tier unless noted.

| Service | Purpose | Cost |
|---|---|---|
| Apple Developer Program | App signing, App Store submission | $99/year |
| App Store Connect | App listing, TestFlight, subscriptions | Included |
| GitHub | Repo + Actions CI/CD | Free (public) / paid private |
| RevenueCat | Subscription management | Free up to $2.5k MTR |
| TelemetryDeck | Privacy-focused analytics | Free up to 1M signals/mo |
| Google Play Console | Play listing, subscriptions, releases | $25 once |
| Firebase | Android push (FCM) | Free |
| Sentry (optional) | Crash reports from the apps and the sidecar | Free tier |
| Contabo VPS | Host Coolify + Supabase + edge functions | ~$7–15/mo |
| Coolify | Self-hosted deploy platform | Free (OSS) |
| Cloudflare | DNS, TLS, Pages for marketing site | Free |
| Domain registrar | `lociate.app` (or your chosen domain) | ~$12/year |

### Domain setup (do this first)

You need at least two subdomains pointing at your Contabo VPS:

- `api.lociate.app` → Supabase Kong gateway
- `edge.lociate.app` → edge functions sidecar

In Cloudflare, create **A records** as **DNS only**, and leave them that way. The apps pin the certificate chain, and turning the Cloudflare proxy on replaces that chain with Cloudflare's, which cuts off every installed app.

---

## 2. Apple Developer Portal

### 2.1 Enroll

Go to <https://developer.apple.com/programs/enroll/>. Individual enrollment is faster (~24h); organization enrollment requires a D-U-N-S number and can take 2+ weeks. Note your **Team ID** (10-char alphanumeric, e.g. `A1B2C3D4E5`) from Membership Details — you'll need it everywhere.

### 2.2 Register the App IDs and the App Group

`DEPLOYMENT.md` §2.1 lists all three: `group.app.lociate.ios`, `app.lociate.ios`, and
`app.lociate.ios.widget` for the widget. The build cannot be signed until the widget has
its own App ID.

### 2.4 APNs Auth Key (for push notifications)

<https://developer.apple.com/account/resources/authkeys/list>

1. Keys → `+` → name `Lociate APNs Key`, enable **Apple Push Notifications service (APNs)**
2. Download the `.p8` file (**one-time download**). Store in 1Password.
3. Record the **Key ID** (10 chars).

This key is reusable across all your apps.

### 2.5 Sign in with Apple — Services ID

Needed for Supabase Auth to validate Apple tokens server-side.

1. Identifiers → `+` → **Services IDs**
2. Description: `Lociate Web Auth`; Identifier: `app.lociate.ios.signin`
3. Enable **Sign in with Apple**, configure:
   - Primary App ID: `app.lociate.ios`
   - Domain: `api.lociate.app`
   - Return URL: `https://api.lociate.app/auth/v1/callback`

### 2.6 Sign in with Apple — Private Key

1. Keys → `+` → name `Lociate Sign in with Apple`, enable **Sign in with Apple**
2. Configure — primary App ID: `app.lociate.ios`
3. Download `.p8`. Record Key ID.

You'll use this to mint the `APPLE_SECRET` JWT in [Section 7](#7-sign-in-with-apple--backend-credentials).

### 2.7 App Store Connect API key

Create it as described in `DEPLOYMENT.md` §2.2. The `ASC_API_KEY` secret is the `.p8` file
**base64-encoded**; the raw file does not work.

### 2.8 Code signing

Follow `DEPLOYMENT.md` §2.3 on a Mac. It creates one distribution certificate and a profile
for each of the two App IDs.

---

## 3. App Store Connect — App Record & Metadata

### 3.1 Create the App

<https://appstoreconnect.apple.com/apps> → `+` → New App

| Field | Value |
|---|---|
| Platform | iOS |
| Name | Lociate |
| Primary Language | English (U.S.) |
| Bundle ID | `app.lociate.ios` |
| SKU | `app.lociate.ios` |
| User Access | Full Access |

### 3.2 App Information (left nav → App Information)

| Field | Value |
|---|---|
| Subtitle | See Appendix A |
| Category (Primary) | Utilities |
| Category (Secondary) | Travel |
| Content Rights | Does not use third-party content |
| Age Rating | See Appendix C |
| Privacy Policy URL | `https://lociate.app/privacy` |
| Marketing URL (optional) | `https://lociate.app` |

### 3.3 Pricing and Availability

- **Price Tier**: Free (subscriptions gate premium features)
- **Availability**: All territories (or restrict if needed)
- **Pre-Order**: Off for V1

### 3.4 App Privacy

This is the data collection questionnaire. **Answer accurately** — see [Appendix C](#appendix-c--privacy-questionnaire-answers) for exact answers matching Lociate's architecture.

### 3.5 Version 1.0 Submission Page

When you create the first submission, you'll fill in:

- **Screenshots**: 6.9" iPhone (1320×2868 or 1290×2796), 3–10 of them. Upload these by hand; the release lane uploads the text only.
- **App Preview Video** (optional but high-converting): 15–30s, portrait, shot at 1080×1920 or 1290×2796.
- **Promotional Text** (170 chars, editable without resubmission) — see Appendix A
- **Description** (4000 chars) — see Appendix A
- **Keywords** (100 chars, comma-separated) — see Appendix A
- **Support URL**: `https://lociate.app/support`
- **Marketing URL**: `https://lociate.app`
- **Copyright**: `© 2026 Pearson Media`
- **Demo Account**: Create a real test account and hand Apple reviewers credentials. Location-based apps get rejected if reviewers can't trigger your core flows.
- **Notes for Reviewer**: Explain that recording requires physical location; include how to test via Simulator location injection.

---

## 4. App Store Connect — Subscriptions (In-App Purchases)

The Lociate app has **6 products** across **3 subscription groups**. Create them in order.

### 4.1 Shared Secret (for RevenueCat webhooks)

Before creating products, grab the App-Specific Shared Secret:

1. App Store Connect → your app → **App Information** → scroll to **App-Specific Shared Secret**
2. Generate → copy → save as `APP_STORE_SHARED_SECRET` (you'll paste this into RevenueCat, not GitHub).

### 4.2 Create Subscription Group: **Lociate Premium**

Features → Subscriptions → `+` Subscription Group → name `Lociate Premium`.

Add two subscriptions in this group (users can only have one active in the group at a time — upgrades/downgrades work automatically):

#### Product: `premium_monthly`

| Field | Value |
|---|---|
| Reference Name | Lociate Premium Monthly |
| Product ID | `premium_monthly` |
| Subscription Duration | 1 Month |
| Price | $3.99 USD (Tier 4) |
| Free Trial | 7 days (Introductory Offer → Free Trial) |
| Family Sharing | **Off** (keep Family for the family tier) |
| Localized Display Name | Lociate Premium (Monthly) |
| Localized Description | See Appendix B |

#### Product: `premium_yearly`

| Field | Value |
|---|---|
| Reference Name | Lociate Premium Yearly |
| Product ID | `premium_yearly` |
| Subscription Duration | 1 Year |
| Price | $29.99 USD (≈ 37% savings) |
| Free Trial | 7 days |
| Family Sharing | Off |
| Localized Display Name | Lociate Premium (Yearly) |
| Localized Description | See Appendix B |

### 4.3 Create Subscription Group: **Lociate Family**

Features → Subscriptions → `+` Subscription Group → name `Lociate Family`.

#### Product: `family_monthly`

| Field | Value |
|---|---|
| Reference Name | Lociate Family Monthly |
| Product ID | `family_monthly` |
| Duration | 1 Month |
| Price | $5.99 USD |
| Free Trial | 7 days |
| Family Sharing | **On** (required) |

#### Product: `family_yearly`

| Field | Value |
|---|---|
| Reference Name | Lociate Family Yearly |
| Product ID | `family_yearly` |
| Duration | 1 Year |
| Price | $44.99 USD |
| Free Trial | 7 days |
| Family Sharing | On |

### 4.4 Create Non-Renewing / Lifetime Products

Lociate has two lifetime SKUs per `RevenueCatConfiguration.swift`. Configure as **Non-Consumable In-App Purchases**, not subscriptions.

Features → In-App Purchases → `+` → Non-Consumable:

#### Product: `lifetime_individual`

| Field | Value |
|---|---|
| Reference Name | Lociate Lifetime Individual |
| Product ID | `lifetime_individual` |
| Price | $59.99 USD |
| Family Sharing | Off |

#### Product: `lifetime_family`

| Field | Value |
|---|---|
| Reference Name | Lociate Lifetime Family |
| Product ID | `lifetime_family` |
| Price | $89.99 USD |
| Family Sharing | On |

### 4.5 Subscription Review Information

Each subscription needs a screenshot showing the paywall UI and a review note. Reviewers will **reject** the first submission if this is missing. Prepare:

- A screenshot of your paywall displaying this exact product
- Review notes: *"Tap Settings → Upgrade → select plan. Free trial auto-converts after 7 days; cancel in Settings → Subscriptions."*

### 4.6 Product IDs — Source of Truth

These must match Swift code exactly:

```swift
// Lociate/Services/RevenueCatConfiguration.swift
// Offering IDs:
//   premium_monthly, premium_yearly
//   family_monthly, family_yearly
//   lifetime_individual, lifetime_family
// Entitlement IDs:
//   premium (granted by: premium_*, lifetime_individual, family_*, lifetime_family)
//   family  (granted by: family_*, lifetime_family only)
```

---

## 5. RevenueCat Dashboard

<https://app.revenuecat.com>

### 5.1 Create Project

- Project Name: `Lociate`
- Default Platform: iOS

### 5.2 Add App Store Connect Credentials

Project Settings → Integrations → App Store Connect:

- Paste the **App-Specific Shared Secret** from §4.1
- Paste the **App Store Connect API Key** from §2.7 (upload `.p8`, enter Key ID + Issuer ID)
- Bundle ID: `app.lociate.ios`

This lets RevenueCat import your subscriptions automatically.

### 5.3 Import Products

Products → Import from App Store Connect. You should see all six product IDs. Confirm import.

### 5.4 Create Entitlements

Entitlements → `+`:

| Entitlement ID | Attached Products |
|---|---|
| `premium` | `premium_monthly`, `premium_yearly`, `lifetime_individual`, `family_monthly`, `family_yearly`, `lifetime_family` |
| `family` | `family_monthly`, `family_yearly`, `lifetime_family` |

Rule: anyone with `family` also has `premium` (family products are attached to both entitlements).

### 5.5 Create Offerings

Offerings → default offering → add packages:

| Package | Duration | Product |
|---|---|---|
| `$rc_monthly` | Monthly | `premium_monthly` |
| `$rc_annual` | Annual | `premium_yearly` |
| `$rc_lifetime` | Lifetime | `lifetime_individual` |
| Custom: `family_monthly` | Monthly | `family_monthly` |
| Custom: `family_yearly` | Annual | `family_yearly` |
| Custom: `family_lifetime` | Lifetime | `lifetime_family` |

### 5.6 Get the public API keys

Project Settings → API Keys → copy the **Public iOS SDK Key** (starts `appl_...`). This is `REVENUECAT_API_KEY` for GitHub Actions. Add a Google Play app to the same project, with the package `app.lociate.android` and the Play service account, and copy its **Public Google SDK Key** (`goog_...`) as `REVENUECAT_ANDROID_API_KEY`. Attach the Play products to the same entitlements and packages.

### 5.7 Configure Webhook → Your Edge Functions

Project Settings → Integrations → Webhooks → `+`:

- URL: `https://edge.lociate.app/api/webhook/revenuecat`
- Authorization header value: a random string from `openssl rand -hex 32`

Save the same string as `REVENUECAT_WEBHOOK_SECRET` in Coolify. The sidecar compares the
two exactly, so if you type `Bearer ` in RevenueCat it has to be in Coolify too. Press
**Send test event**: the answer must be 200. A 401 means that the two values differ.

---

## 6. TelemetryDeck

<https://dashboard.telemetrydeck.com>

1. Sign up with Apple or email
2. Create Organization → App: `Lociate iOS`
3. Copy the **App ID** (UUID format, e.g. `550E8400-E29B-41D4-A716-446655440000`)
4. Save as `TELEMETRYDECK_APP_ID` for GitHub Actions

No further config needed in the dashboard — the Swift client sends signals directly.

---

## 7. Sign in with Apple — Backend Credentials

Supabase GoTrue validates Apple tokens by minting a client-secret JWT. You need:

- `APPLE_CLIENT_ID` = `app.lociate.ios` (the native app bundle ID — NOT the Services ID)
- `APPLE_SECRET` = a JWT you generate and rotate every ~6 months

### Generate APPLE_SECRET

Use the `.p8` from §2.6 and this Node.js snippet (run locally, one-time):

```javascript
// gen-apple-secret.mjs — run: node gen-apple-secret.mjs
import jwt from 'jsonwebtoken';
import fs from 'fs';

const teamId = 'YOUR_TEAM_ID';           // from §2.1
const keyId  = 'YOUR_APPLE_KEY_ID';      // from §2.6
const clientId = 'app.lociate.ios';
const privateKey = fs.readFileSync('./AuthKey_YOUR_APPLE_KEY_ID.p8');

const token = jwt.sign({}, privateKey, {
  algorithm: 'ES256',
  expiresIn: '180d',  // Apple max is 6 months
  audience: 'https://appleid.apple.com',
  issuer: teamId,
  subject: clientId,
  keyid: keyId,
});
console.log(token);
```

`npm i jsonwebtoken` first. The output is a long JWT — this is `APPLE_SECRET`.

**Set a calendar reminder to rotate every 5 months.**

---

## 8. Self-Hosted Supabase on Coolify

Lociate's backend is defined in `backend/docker-compose.prod.yml` — Postgres+PostGIS, GoTrue, PostgREST, Realtime, Storage, Kong gateway, Redis, plus the edge-functions sidecar. Use this file and no other on a server:
`backend/docker-compose.yml` is for local development, publishes the database port, and
falls back to weak default passwords.

### 8.1 Coolify Project Setup

1. SSH into Contabo VPS, install Coolify if not done: <https://coolify.io/docs/installation>
2. In Coolify UI → **New Project** → `Lociate Production`
3. Add server (localhost if Coolify is on the VPS itself)

### 8.2 Deploy the Stack

**Option A — via Docker Compose (recommended):**

1. In Coolify → New Resource → **Docker Compose**
2. Source: Public Repository → `https://github.com/dj-pearson/Loci`
3. Branch: `master`; base directory: `/backend`
4. Compose file: `docker-compose.prod.yml`
5. Set `KONG_DOMAIN=api.lociate.app` and `EDGE_DOMAIN=edge.lociate.app`. The Traefik labels
   in the compose file do the routing and the certificates, so no domain mapping is needed
   in the Coolify UI. The external Docker network `proxy` has to exist.

**Option B — Coolify-native Supabase template:**

Coolify ships a Supabase one-click. If you use it, you'll miss the Lociate-specific edge-functions service and the PostGIS extension. Stick with Option A.

### 8.3 Environment Variables (Coolify → Environment Variables tab)

`backend/docker-compose.prod.yml` is the authority for what must be set: a deploy stops and
names the first required variable that is missing. `backend/.env.example` shows the shape of
each value. Generate the random ones first. Every command prints a single line, which
matters because an environment value cannot contain a line break:

```bash
openssl rand -hex 32   # POSTGRES_PASSWORD (hex: it is used inside a URL)
openssl rand -hex 64   # JWT_SECRET
openssl rand -hex 8    # REALTIME_ENC_KEY (exactly 16 characters)
openssl rand -hex 64   # REALTIME_SECRET_KEY_BASE
openssl rand -hex 32   # INTERNAL_JOB_TOKEN
```

For `ANON_KEY` and `SERVICE_ROLE_KEY`, generate JWTs signed with `JWT_SECRET`. Supabase provides a generator: <https://supabase.com/docs/guides/self-hosting#api-keys> — paste your `JWT_SECRET`, it spits out both keys (expires 10 years out by default).

| Variable | Value | Notes |
|---|---|---|
| `POSTGRES_PASSWORD` | generated | **Secret** |
| `POSTGRES_DB` | `lociate` | The default; set it only to change it |
| `JWT_SECRET` | generated | **Secret**. Shared by Auth, REST, Realtime and Storage |
| `ANON_KEY` | JWT, role `anon` | Public. The same value is the `SUPABASE_ANON_KEY` GitHub secret |
| `SERVICE_ROLE_KEY` | JWT, role `service_role` | **Secret**. Bypasses every access rule |
| `KONG_DOMAIN`, `EDGE_DOMAIN` | `api.lociate.app`, `edge.lociate.app` | Hostnames without `https://` |
| `API_EXTERNAL_URL` | `https://api.lociate.app` | Also the `SUPABASE_URL` GitHub secret |
| `SITE_URL` | `https://lociate.app` | |
| `ADDITIONAL_REDIRECT_URLS` | `lociate://auth-callback` | |
| `APPLE_CLIENT_ID` | `app.lociate.ios` | Bundle ID, not the Services ID |
| `APPLE_SECRET` | JWT from §7 | **Secret**. Expires after 6 months |
| `REALTIME_ENC_KEY`, `REALTIME_SECRET_KEY_BASE` | generated | **Secret** |
| `REVENUECAT_WEBHOOK_SECRET` | from §5.7 | **Secret** |
| `INTERNAL_JOB_TOKEN` | generated | **Secret**. Lets you start the digest by hand; leave it unset to disable that route |
| `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_TOPIC` | from §2.4; the topic is `app.lociate.ios` | iOS push. **Secret** (the first) |
| `FCM_SERVICE_ACCOUNT_JSON` | Firebase service account | Android push. **Secret** |
| `SENTRY_DSN` | Sentry | Optional |

In Coolify: mark every "Secret" variable with the **Is Secret** toggle so it's masked in logs.

### 8.4 Run Database Migrations

Production migrations never run by themselves. Run them after every deploy that adds a file
to `backend/migrations/`, before relying on the new code. The database has no public port,
so connect through an SSH tunnel to the Postgres container's address:

```bash
# on the server: docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' <postgres container>
ssh -N -L 5433:<container address>:5432 <user>@<server> &
export PGHOST=localhost PGPORT=5433 PGUSER=postgres PGDATABASE=lociate
read -rs PGPASSWORD && export PGPASSWORD
scripts/apply-migrations.sh --dry-run
scripts/apply-migrations.sh
scripts/apply-migrations.sh --status
```

Take a backup before a migration on a database that holds real notes. Don't run the files
with `psql` by hand, because the runner then has no record of them.

### 8.5 Create the Audio Storage Bucket

Migration `005_storage_bucket.sql` creates the private `loci-audio` bucket and later
migrations adjust its access rules. Check the result:

```sql
SELECT id, public, file_size_limit, allowed_mime_types FROM storage.buckets;
```

`public` must be `f`.

### 8.6 Configure Apple Auth in GoTrue

If the env vars above are set correctly, GoTrue auto-enables Apple provider. Verify by hitting:

```
GET https://api.lociate.app/auth/v1/settings
```

Should return JSON listing `apple` in `external` providers.

---

## 9. Edge Functions Sidecar on Coolify

The sidecar (Node and Hono) is part of `backend/docker-compose.prod.yml` and deploys with the
rest of the stack. Its variables are in §8.3; the compose file passes them on and sets
`SUPABASE_URL` to the internal Kong address.

### 9.1 Routes

The apps call these through Kong as `https://api.lociate.app/functions/v1/api/...`.
[docs/API_CONTRACT.md](docs/API_CONTRACT.md) has the request and response of each one.

| Route | Caller |
|---|---|
| `POST /api/household/invite/generate`, `/validate`, `/accept`, `/revoke` | Apps |
| `POST /api/household/notify-share` | Apps |
| `POST /api/account/delete` | Apps |
| `POST /api/webhook/revenuecat` | RevenueCat, on `edge.lociate.app` |
| `POST /api/digest/run` | You, with `INTERNAL_JOB_TOKEN` |
| `GET /api/health` | Uptime monitor. 503 names the dependency that is down |
| `GET /api/health/live` | Container health check. Says only that the process runs |

### 9.2 Scheduled jobs

They run inside the container, so there is no external scheduler to set up:

- the weekly digest, checked every hour and sent at 10:00 on Sunday in each user's time zone
- clean-up of old login attempts, daily
- final removal of notes deleted more than 30 days ago, with their audio, daily

Each run logs `cron completed` with the job name.

---

## 10. GitHub Actions secrets

`DEPLOYMENT.md` §6 has the only full table: every secret for both platforms, its format and
the workflows that read it. `DEPLOYMENT.md` §7 describes the workflows.

---

## 11. Final Pre-Submission Checklist

Work top-to-bottom. Each item must be ✅ before hitting *Submit for Review*.

### Backend
- [ ] `https://api.lociate.app/auth/v1/settings` returns 200 with `apple` provider
- [ ] `https://api.lociate.app/rest/v1/loci?select=id` with only the `apikey` header is refused, because `anon` has no table access
- [ ] `https://edge.lociate.app/api/health` returns 200
- [ ] `scripts/apply-migrations.sh --status` lists every file in `backend/migrations/` as applied
- [ ] Storage bucket `loci-audio` exists and is **private**
- [ ] RLS enabled on every table (`SELECT tablename FROM pg_tables WHERE schemaname='public' AND rowsecurity=false;` returns empty)

### iOS build
- [ ] The **TestFlight** workflow is green for the newest master commit, and the build shows up in TestFlight
- [ ] Install TestFlight build on physical device; confirm:
  - [ ] Sign in with Apple works → user row appears in Supabase `auth.users`
  - [ ] Record voice note → audio uploads to `loci-audio` bucket
  - [ ] Background geofence triggers while walking past a pinned location
  - [ ] Paywall shows all 6 products with correct localized pricing
  - [ ] Purchase flow (use StoreKit Config sandbox account) completes; RevenueCat dashboard shows the event; webhook fires edge function; user's `premium` entitlement updates in backend

### App Store Connect
- [ ] All 6 subscription/IAP products: **Ready to Submit**
- [ ] Subscription review screenshots uploaded
- [ ] App Privacy questionnaire complete ([Appendix C](#appendix-c--privacy-questionnaire-answers))
- [ ] Age rating set
- [ ] 3+ screenshots per required device size
- [ ] Description, keywords, promo text filled ([Appendix A](#appendix-a--store-listing-copy))
- [ ] Privacy policy + support URLs live and reachable
- [ ] Demo account credentials entered in Review Information
- [ ] Reviewer notes explain geofence testing ("Use Simulator → Features → Location → Custom to trigger geofences")
- [ ] Build selected
- [ ] Export compliance answered (ITSAppUsesNonExemptEncryption = false matches `Info.plist`)

### Android
- [ ] The Play bundle from **Release - Google Play** installs from the internal track, signs in, records, and shows Play prices
- [ ] `https://lociate.app/.well-known/assetlinks.json` contains the Play App Signing fingerprint, and a shared link opens the app

### Submit
- [ ] Run **Release - App Store** with version `1.0.0` and `first_release` ticked, and approve it. This submits the build for review, so leave it until everything above is done
- [ ] After approval, press **Release this version** in App Store Connect. Nothing goes live before you do

---

## Appendix A — Store listing copy

The listing text lives in the repository, and the App Store release workflow uploads it. Edit
the files, not the App Store Connect form, or the next release overwrites your change.

| Store | Files |
|---|---|
| App Store | [Lociate/fastlane/metadata/en-US](Lociate/fastlane/metadata/en-US) |
| Google Play | [android/fastlane/metadata/android/en-US](android/fastlane/metadata/android/en-US), pasted into Play Console by hand |

`python3 scripts/check-store-metadata.py` checks every length limit. Before the
first submission, fill in the contact and the demo user under `review_information/`,
`phone_number.txt` included. The demo password goes in the `APP_REVIEW_DEMO_PASSWORD` GitHub
secret and never in the repository, which is public.

---

## Appendix B — Subscription Localized Metadata

Each subscription in App Store Connect needs a **Display Name** (30 chars) and **Description** (45 chars — *yes, only 45*) per locale. English (U.S.) examples:

| Product | Display Name | Description |
|---|---|---|
| `premium_monthly` | Lociate Premium Monthly | Unlimited places, sync, search, widget |
| `premium_yearly` | Lociate Premium Yearly | Unlimited places plus 37% off monthly |
| `family_monthly` | Lociate Family Monthly | Premium for up to 6 family members |
| `family_yearly` | Lociate Family Yearly | Family plan, 37% off the monthly price |
| `lifetime_individual` | Lociate Lifetime | Premium forever, no subscription |
| `lifetime_family` | Lociate Family Lifetime | Family plan forever, no subscription |

---

## Appendix C — Privacy Questionnaire Answers

Based on the current architecture (Apple Speech on-device, self-hosted Supabase, TelemetryDeck, RevenueCat). **Verify each answer against the shipping build** — Apple rejects apps whose privacy labels don't match observed behavior.

### Data Types Collected

| Category | Type | Collected? | Linked to User? | Tracking? | Purpose |
|---|---|---|---|---|---|
| Contact Info | Email | Yes (Apple Sign In) | Yes | No | App Functionality, Account Management |
| Contact Info | Name | Yes (Apple Sign In, optional) | Yes | No | Personalization |
| Location | Precise Location | Yes | Yes | No | App Functionality (core feature) |
| User Content | Audio Data | Yes | Yes | No | App Functionality |
| User Content | Other (transcripts) | Yes | Yes | No | App Functionality |
| Identifiers | User ID | Yes | Yes | No | App Functionality |
| Usage Data | Product Interaction | Yes (TelemetryDeck, anonymous) | No | No | Analytics |
| Diagnostics | Crash Data | Yes, if `SENTRY_DSN` is set (Sentry) | No | No | App Functionality |
| Purchases | Purchase History | Yes (RevenueCat) | Yes | No | App Functionality |

### Tracking

**Does your app track users?** → **No**. Lociate uses no cross-app tracking, no IDFA, no ad networks.

### Data Security

- Encryption in transit: Yes (TLS 1.2+ with cert pinning)
- Encryption at rest: on the phone, yes. On the server, only if the VPS disk is encrypted; check with the host before you claim it
- Privacy policy URL: `https://lociate.app/privacy`

### Age Rating

- **4+** (no objectionable content). If user-generated content (voice notes in shared households) is surfaced to Apple, bump to **12+** due to "Infrequent/Mild Mature/Suggestive Themes" — pick the conservative answer on your first submission.

---

## Where to go when things break

- **TestFlight build "missing compliance"** — `ITSAppUsesNonExemptEncryption=false` in `Info.plist` is already set; re-verify before panicking.
- **Apple Sign In returns error in production** — 95% of the time it's `APPLE_SECRET` expired (6-month max). Regenerate per §7.
- **RevenueCat webhook 401s** — `REVENUECAT_WEBHOOK_SECRET` differs from the Authorization header value in RevenueCat. They must be identical (§5.7).
- **Cert pinning fails in CI but works locally** — `CERT_PIN_HASH` was captured against a different cert than the one Coolify is currently serving. Extract it again as in `DEPLOYMENT.md` §5.
- **Reviewer rejects IAP** — 90% of the time it's missing subscription review screenshots per product. See §4.5.

`DEPLOYMENT.md` §13 covers build and signing errors, §9 rollback, and §11 incidents.
