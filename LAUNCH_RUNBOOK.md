# Lociate — Launch Runbook

How to take Lociate from empty store accounts and a fresh VPS to a submission in both
stores. The sections are sorted by service, not by time: work through them in the order of
[section 1.2](#12-the-order-to-work-in), because several steps wait days for someone else.

This document covers the store listings, the subscription products and the server.
`DEPLOYMENT.md` covers signing, certificate pins, GitHub secrets, the workflows, rollback and
rotation, so those are linked from here and not repeated.

---

## Table of Contents

1. [Prerequisites & Accounts to Create](#1-prerequisites--accounts-to-create)
2. [Apple Developer Portal](#2-apple-developer-portal), and
   2b. [Google Play](#2b-google-play)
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

Free tier unless noted. [Section 1.2](#12-the-order-to-work-in) says which of them to open first.

| Service | Purpose | Cost |
|---|---|---|
| Apple Developer Program | App signing, App Store submission | $99/year |
| App Store Connect | App listing, TestFlight, subscriptions | Included |
| GitHub | Repo + Actions CI/CD | Free (public) / paid private |
| RevenueCat | Subscription management | Free up to $2.5k MTR |
| TelemetryDeck | Privacy-focused analytics (iOS) | Free tier, see its pricing page |
| Google Play Console | Play listing, subscriptions, releases | $25 once |
| Firebase | Android push (FCM) | Free |
| Google Cloud | Maps key for Android, RevenueCat's access to Play. Maps needs a billing account | Free tier |
| Transactional mail provider | Address confirmation and password resets (§8.3) | Free tier or a few dollars a month |
| S3-compatible storage, at another company than the server's | Encrypted backups (§8.7) | Cents per month at this size |
| Sentry (optional) | Crash reports from the apps and the sidecar | Free tier |
| Contabo VPS | Host Coolify + Supabase + edge functions | ~$7–15/mo |
| Coolify | Self-hosted deploy platform | Free (OSS) |
| Cloudflare | DNS, TLS, Pages for marketing site | Free |
| Domain registrar | `lociate.app` (or your chosen domain) | ~$12/year |

### 1.1 Domain setup

As soon as the VPS has an address, you need two subdomains pointing at your Contabo VPS:

- `api.lociate.app` → Supabase Kong gateway
- `edge.lociate.app` → edge functions sidecar

In Cloudflare, create **A records** as **DNS only**, and leave them that way. The apps pin the certificate chain, and turning the Cloudflare proxy on replaces that chain with Cloudflare's, which cuts off every installed app.

### 1.2 The order to work in

**On the first day, start everything that waits for someone else.** Together these take
weeks, and nothing you do later makes them faster.

| Start | Typical wait | Where |
|---|---|---|
| Apple Developer enrollment | a day for a person, two weeks or more for a company without a D-U-N-S number | §2.1 |
| Google Play account, with its identity check. A new personal account also owes Google a closed test: 12 testers for 14 days in a row | days for the check, three weeks or more for the test | §2b |
| Paid Apps Agreement, bank and tax forms, once Apple has let you in. The payments profile at Google | a day or two | §4.0, §2b |
| The domain, then the mail provider, with its SPF and DKIM records in the domain's DNS | hours to days until it lets you write to anyone | §8.3 |

**Then go through the rest in this order.** Each step needs something from the ones above it.

1. Order the VPS and set the two DNS records (§1.1).
2. Apple portal: App IDs, the keys and the signing certificate (§2.2 to §2.8). Then the empty
   app records in both stores (§3.1; section 2 of the Play guide, step 1).
3. The RevenueCat project with both apps in it, and its three API keys (§5.1, §5.6). The
   server refuses to start without the secret one. TelemetryDeck (§6), Firebase and the Maps
   key (`DEPLOYMENT.md` §3.3, §4).
4. The Apple secret (§7), the backup key and bucket (§8.7, steps 1 to 5), then the server
   (§8). Go on when both checks at the end of §8.2 pass.
5. The RevenueCat webhook (§5.7), which needs the running server.
6. The certificate pins, taken from the running server, and all GitHub secrets
   (`DEPLOYMENT.md` §3, §5, §6), with the `RUNNER_MACOS` variable. In the same sitting, the
   repository settings in [SECURITY.md](SECURITY.md#repository-settings-the-pipeline-depends-on).
7. The first Android bundle, which goes to Play by hand (Play guide, section 2). Google then
   shows the signing fingerprints that the website and the Maps key need.
8. The website (`DEPLOYMENT.md` §8). Its build stops without the Apple team ID and that
   fingerprint, and both stores ask for its privacy page.
9. RevenueCat's own service account for Google Play, which can take 36 hours to work, and
   with it the developer notifications (Play guide, section 5).
10. The six products in both stores (§4; Play guide, section 4) and their import into
    RevenueCat (§5.2 to §5.5).
11. The demo account, on the running server. Then the two Play declarations with their
    videos, the other forms and the closed test (Play guide, sections 3 and 7). The location
    review can take a week or longer, and a rejection starts it again.
12. The TestFlight build (`DEPLOYMENT.md` §7.1). Take the paywall screenshots for §4.5 from
    it, and test on real phones.
13. Listings, screenshots and privacy answers (§3, the appendices, `LAUNCH_CHECKLIST.md`
    §2b), then [section 11](#11-final-pre-submission-checklist).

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

### 2.5 Sign in with Apple — no Services ID

The apps sign in natively and Supabase Auth checks the token against the bundle ID, so no
Services ID is needed. Apple's web sign-in would need one, and Lociate doesn't use it.

### 2.6 Sign in with Apple — Private Key

1. Keys → `+` → name `Lociate Sign in with Apple`, enable **Sign in with Apple**
2. Configure — primary App ID: `app.lociate.ios`
3. Download `.p8`. Record Key ID.

You'll use this to make the `APPLE_SECRET` JWT in [Section 7](#7-sign-in-with-apple--backend-credentials).

### 2.7 App Store Connect API key

The team's key is already stored as the `IOS_ASC_KEY_ID`, `IOS_ASC_ISSUER_ID` and
`IOS_ASC_KEY_BASE64` secrets. To make a new one, follow `DEPLOYMENT.md` §2.2.
`IOS_ASC_KEY_BASE64` is the `.p8` file **base64-encoded**; the raw file does not work.

### 2.8 Code signing

Signing is automatic and needs no Mac: the workflows sign the archive with the Apple
Development certificate in `IOS_DEV_CERT_BASE64`, and xcodebuild fetches the App Store
profiles of both App IDs and the cloud-managed distribution certificate through the API key
(`DEPLOYMENT.md` §2.3).

---

## 2b. Google Play

[android/PLAY_CONSOLE.md](android/PLAY_CONSOLE.md), "the Play guide" in this document, has
every step from the empty account to production. Read its sections 1 and 3 before anything
else on Android, because they decide the launch date:

- A personal account created after 13 November 2023 has to run a closed test with at least 12
  testers for 14 days in a row before it may apply for production.
- Background location and the microphone service each need a declaration with a video of the
  app on a phone. No release goes out before Google approves the first one.
- Google refunds a purchase that nobody acknowledged within three days. RevenueCat
  acknowledges them, with a service account of its own. The account that GitHub releases with
  has no rights to do that.

The Android signing key and the service account for GitHub are in `DEPLOYMENT.md` §3.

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

- **Screenshots**: 6.9" iPhone at 1320×2868 and 13" iPad at 2064×2752, portrait, 3–10 of each. The iPad set is required because the app runs on iPad. Upload these by hand; the release lane uploads the text only.
- **App Preview Video** (optional but high-converting): 15–30s, portrait, recorded on a 6.9" iPhone and exported at the preview size App Store Connect lists for that display.
- **Promotional Text** (170 chars, editable without resubmission) — see Appendix A
- **Description** (4000 chars) — see Appendix A
- **Keywords** (100 chars, comma-separated) — see Appendix A
- **Support URL**: `https://lociate.app/support`
- **Marketing URL**: `https://lociate.app`
- **Copyright** and **categories**: the release lane sets these from the files in Appendix A
- **Demo Account**: `reviewer@lociate.app`, or whatever `review_information/demo_user.txt` says. Create it on the production server, give it the Family plan as in section 3.4 of the [Play guide](android/PLAY_CONSOLE.md), and add a few notes and a household. Google gets the same account. Location-based apps get rejected if reviewers can't trigger your core flows.
- **Notes for Reviewer**: `review_information/notes.txt`, uploaded by the release lane. It explains background location and how to test an alert

---

## 4. App Store Connect — Subscriptions (In-App Purchases)

The Lociate app has **6 products**: four subscriptions in **one group**, and two one-time
purchases. One group matters: Apple lets a person hold one subscription per group, so moving
from Premium to Family replaces the first. With two groups they would pay for both.

These are the prices the website quotes too (`web/src/config.ts`), so change them together.
The apps show whatever the store returns.

### 4.0 Paid Apps agreement, tax and banking

Do this first. App Store Connect → **Business** → Agreements: the account holder accepts the
**Paid Apps Agreement**, then fills in the bank account and the tax forms. Wait until the
agreement shows **Active**, which can take a day or two. Until then the App Store returns no
products to any build, sandbox included: the paywall stays empty and nothing in the app or
in RevenueCat says why.

### 4.1 Shared Secret (for RevenueCat)

Before creating products, grab the App-Specific Shared Secret:

1. App Store Connect → your app → **App Information** → scroll to **App-Specific Shared Secret**
2. Generate → copy → save as `APP_STORE_SHARED_SECRET` (you'll paste this into RevenueCat, not GitHub).

### 4.2 Create Subscription Group: **Lociate**

Monetization → Subscriptions → `+` Subscription Group → name `Lociate`. Put all four
subscriptions in it, and in the group's level list rank both Family products above both
Premium products, so that Premium to Family counts as an upgrade and takes effect at once.

#### Product: `premium_monthly`

| Field | Value |
|---|---|
| Reference Name | Lociate Premium Monthly |
| Product ID | `premium_monthly` |
| Subscription Duration | 1 Month |
| Price | $3.99 USD |
| Free Trial | 7 days (Introductory Offer → Free Trial) |
| Family Sharing | **Off** (keep Family for the family tier) |
| Localized Display Name, Description | See Appendix B |

#### Product: `premium_yearly`

| Field | Value |
|---|---|
| Reference Name | Lociate Premium Yearly |
| Product ID | `premium_yearly` |
| Subscription Duration | 1 Year |
| Price | $29.99 USD (≈ 37% savings) |
| Free Trial | 7 days |
| Family Sharing | Off |
| Localized Display Name, Description | See Appendix B |

### 4.3 Family products, in the same group

Apple's own **Family Sharing** switch is separate from Lociate households. The app doesn't need
it: the subscriber creates the household and invites the others. Turning it on gives every
member of the buyer's Apple family the Family plan as well, and Apple doesn't let you turn it
off again, so decide before you switch it on.

#### Product: `family_monthly`

| Field | Value |
|---|---|
| Reference Name | Lociate Family Monthly |
| Product ID | `family_monthly` |
| Duration | 1 Month |
| Price | $5.99 USD |
| Free Trial | 7 days |
| Family Sharing | Optional, see above |

#### Product: `family_yearly`

| Field | Value |
|---|---|
| Reference Name | Lociate Family Yearly |
| Product ID | `family_yearly` |
| Duration | 1 Year |
| Price | $44.99 USD |
| Free Trial | 7 days |
| Family Sharing | Optional, see above |

### 4.4 Create Lifetime Products

Lociate has two lifetime SKUs per `RevenueCatConfiguration.swift`. Configure as **Non-Consumable In-App Purchases**, not subscriptions.

Monetization → In-App Purchases → `+` → Non-Consumable:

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
| Family Sharing | Optional, see §4.3 |

### 4.5 Subscription Review Information

Come back to this when a TestFlight build shows the paywall. Each subscription needs a screenshot showing the paywall UI and a review note. Reviewers will **reject** the first submission if this is missing. Prepare:

- A screenshot of your paywall displaying this exact product
- Review notes: *"Tap Settings → Manage Subscription → select plan. Free trial auto-converts after 7 days; cancel in Settings → Subscriptions."*

### 4.6 Product IDs — Source of Truth

These must match Swift code exactly:

```swift
// Lociate/Services/RevenueCatConfiguration.swift
// Product IDs, which are also the RevenueCat package IDs (§5.5):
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
- Upload an **In-App Purchase Key**. That's a separate key: App Store Connect → Users and Access → Integrations → **In-App Purchase**. Download the `.p8`, which Apple offers once, and enter its Issuer ID too. RevenueCat asks for it in every App Store app
- Paste the **App Store Connect API Key** from §2.7 (upload `.p8`, enter Key ID + Issuer ID). It lets RevenueCat import your products
- Bundle ID: `app.lociate.ios`
- Under **Apple Server to Server notification settings**, press **Apply in App Store Connect**. Without it a refunded lifetime purchase stays active until the customer opens the app again

### 5.3 Import Products

Products → Import from App Store Connect. You should see all six product IDs. Confirm import.
Import the six Google products too, once RevenueCat shows **Valid credentials** for the Play app.

### 5.4 Create Entitlements

Entitlements → `+`:

| Entitlement ID | Attached Products |
|---|---|
| `premium` | `premium_monthly`, `premium_yearly`, `lifetime_individual`, `family_monthly`, `family_yearly`, `lifetime_family` |
| `family` | `family_monthly`, `family_yearly`, `lifetime_family` |

Attach the Google products to the same entitlements, and in §5.5 to the same packages.

Rule: anyone with `family` also has `premium` (family products are attached to both entitlements).

### 5.5 Create Offerings

Offerings → default offering → add six packages. For each one choose **Custom** and type the
identifier exactly. The iOS app finds a plan by its package identifier, so RevenueCat's
built-in ones, such as `$rc_monthly`, leave that plan without a buy button.

| Package | Duration | Product |
|---|---|---|
| `premium_monthly` | Monthly | `premium_monthly` |
| `premium_yearly` | Annual | `premium_yearly` |
| `lifetime_individual` | Lifetime | `lifetime_individual` |
| `family_monthly` | Monthly | `family_monthly` |
| `family_yearly` | Annual | `family_yearly` |
| `lifetime_family` | Lifetime | `lifetime_family` |

Mark this offering as **current**. The app reads no other.

### 5.6 Get the public API keys

Project Settings → API Keys → copy the **Public iOS SDK Key** (starts `appl_...`). This is `REVENUECAT_API_KEY` for GitHub Actions. Add a Google Play app to the same project, with the package `app.lociate.android`, and copy its **Public Google SDK Key** (`goog_...`) as `REVENUECAT_ANDROID_API_KEY`.

The Play app also needs a service account **of its own**, set up as in section 5 of the
[Play guide](android/PLAY_CONSOLE.md). Don't give it the one GitHub releases with: that one
can't see or acknowledge orders, and Google refunds every purchase after three days.

Then make a **secret** key for the server: `+ New secret API key`, API version **V1**. It starts
with `sk_...` and goes in Coolify as `REVENUECAT_SECRET_API_KEY` (§8.3), never in an app or in
GitHub. When a plan ends, the server asks RevenueCat with it what else the customer has, so
someone with a lifetime plan keeps it when an old subscription runs out. The server also uses
it for a plan that was bought before the account existed.

### 5.7 Configure Webhook → Your Edge Functions

Project Settings → Integrations → Webhooks → `+`:

- URL: `https://edge.lociate.app/api/webhook/revenuecat`
- Authorization header value: the `REVENUECAT_WEBHOOK_SECRET` that §8.3 generated for Coolify

The server has to be running for this. The sidecar compares the two exactly, so if you type `Bearer ` in RevenueCat it has to be in Coolify too. Press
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

GoTrue accepts an Apple sign-in when the token was issued for `APPLE_CLIENT_ID`. The secret is
for something else: the sidecar uses it to revoke the Apple grant when someone deletes their
account, which Apple requires. GoTrue only insists that it isn't empty. You need:

- `APPLE_CLIENT_ID` = `app.lociate.ios` (the bundle ID)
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

Lociate's backend is defined in `backend/docker-compose.prod.yml`: Postgres with PostGIS,
GoTrue, PostgREST, Storage, the Kong gateway, Redis, the edge-functions sidecar, a
`migrate` job and a daily backup. Use this file and no other on a server.
`backend/docker-compose.yml` is for local development: it publishes the database port and
lets anyone register an address without confirming it.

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
5. Leave "Predefined network" at its default, the stack's own network. The compose file
   attaches the two containers that the proxy has to reach, and the database isn't one of
   them. Set `KONG_DOMAIN=api.lociate.app` and `EDGE_DOMAIN=edge.lociate.app`, with both
   names pointing at the server in DNS. The Traefik labels in the compose file do the routing
   and the certificates, so leave the domain fields in the Coolify UI empty.
6. In the resource's configuration, turn **off** "Escape special characters in labels". It is
   on by default, and Traefik then sees the text `${KONG_DOMAIN}` instead of the hostname.
7. Set the variables in §8.3, those for backups included, and deploy. The first start takes a
   few minutes: the database is prepared, the services create their own tables, `migrate`
   applies the migrations, and the sidecar starts last. `migrate` then shows as exited, which
   is how it should look.
8. Check that both names get through, before you go on:

   ```bash
   curl -sS -o /dev/null -w '%{http_code}\n' https://api.lociate.app/rest/v1/   # 401, from Kong
   curl -sS -w '\n%{http_code}\n' https://edge.lociate.app/api/health          # 200
   ```

   A 404 with the text `404 page not found` comes from the proxy and means it has no route.
   Look at the labels and the networks it sees:

   ```bash
   docker inspect -f '{{json .Config.Labels}}' <kong container> | tr ',' '\n' | grep traefik
   docker network inspect coolify -f '{{range .Containers}}{{.Name}} {{end}}'
   ```

   The first has to show `Host(`api.lociate.app`)` with no `$`. The second has to list
   `coolify-proxy`, the Kong container and the edge-functions container. A certificate error
   means that Let's Encrypt could not reach port 80; `docker logs coolify-proxy` says why.

   A 503 from `/api/health` means that the sidecar runs and can't reach something. This names
   it; then look at that container's log:

   ```bash
   curl -sS -H "Authorization: Bearer <INTERNAL_JOB_TOKEN>" https://edge.lociate.app/api/health
   ```

The networks in the compose file were checked against the source of Coolify 4.0.0 to 4.7.13,
not on a running Coolify. The defaults fit the proxy that Coolify installs: entry point `https`, network `coolify`. For
another Traefik, set `TRAEFIK_ENTRYPOINT` and `PROXY_NETWORK`.

**Option B — Coolify-native Supabase template:**

Coolify ships a Supabase one-click. If you use it, you'll miss the Lociate-specific edge-functions service and the PostGIS extension. Stick with Option A.

### 8.3 Environment Variables (Coolify → Environment Variables tab)

`backend/docker-compose.prod.yml` is the authority for what must be set: a deploy stops and
names every required variable that is missing. Generate the random values and the two API
keys on your own machine:

```bash
scripts/generate-backend-env.sh
```

It prints every variable with the generated ones filled in. Paste that into Coolify and add
the rest. **Run it once.** A second run makes a new `JWT_SECRET`, which signs everyone out,
and a new `ANON_KEY`, which cuts off every installed app.

Keep a copy of the finished list in your password manager. The backups don't contain it, and
a restored server needs the same `JWT_SECRET` and `ANON_KEY`.

**Email.** New accounts have to confirm their address and password resets arrive by email,
so the server needs an SMTP account at a transactional mail provider. Add the provider's
SPF and DKIM records to the DNS of the sender's domain, or the messages land in spam. Port
587 must be open for outgoing traffic; some hosts block it until you ask.

| Variable | Value | Notes |
|---|---|---|
| `POSTGRES_PASSWORD` | generated | **Secret**. Letters and digits only. Changing it here later does not change it in the database |
| `POSTGRES_DB` | `lociate` | The default; set it only to change it |
| `JWT_SECRET` | generated | **Secret**. Shared by Auth, REST and Storage |
| `ANON_KEY` | JWT, role `anon` | Public. The same value is the `SUPABASE_ANON_KEY` GitHub secret |
| `SERVICE_ROLE_KEY` | JWT, role `service_role` | **Secret**. Bypasses every access rule |
| `KONG_DOMAIN`, `EDGE_DOMAIN` | `api.lociate.app`, `edge.lociate.app` | Hostnames without `https://` |
| `TRAEFIK_ENTRYPOINT`, `PROXY_NETWORK` | `https`, `coolify` | Optional. The names Coolify's proxy uses; see §8.2 |
| `API_EXTERNAL_URL` | `https://api.lociate.app` | Also the `SUPABASE_URL` GitHub secret |
| `SITE_URL` | `https://lociate.app` | |
| `ADDITIONAL_REDIRECT_URLS` | `lociate://auth-callback` | Lets the links in emails open the app |
| `APPLE_CLIENT_ID` | `app.lociate.ios` | The bundle ID |
| `APPLE_SECRET` | JWT from §7 | **Secret**. Expires after 6 months |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASS` | from the mail provider; the port is usually `587` | **Secret** (the last) |
| `SMTP_ADMIN_EMAIL`, `SMTP_SENDER_NAME` | the sender's address, `Lociate` | An address on a domain set up at the provider |
| `RATE_LIMIT_TOKEN`, `RATE_LIMIT_VERIFY` | `150`, `30` | Optional. Requests per address in 5 minutes |
| `RATE_LIMIT_EMAIL_SENT` | `100` | Optional. Emails per hour for the whole server. Raise it if sign-ups fail with 429 |
| `REVENUECAT_WEBHOOK_SECRET` | generated | **Secret**. The same string goes in RevenueCat, §5.7 |
| `REVENUECAT_SECRET_API_KEY` | from §5.6, `sk_...` | **Secret** |
| `REVENUECAT_WEBHOOK_SIGNING_SECRET` | RevenueCat, if signing is on there | Optional. **Secret** |
| `INTERNAL_JOB_TOKEN` | generated | **Secret**. Lets you start the digest by hand; leave it unset to disable that route |
| `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_TOPIC` | from §2.4; the topic is `app.lociate.ios` | iOS push. **Secret** (the first). The key goes in on one line, with `\n` for each line break: `awk '{printf "%s\\n", $0}' AuthKey_XXXXXXXXXX.p8` |
| `FCM_SERVICE_ACCOUNT_JSON` | Firebase → Project settings → Service accounts → Generate new private key | Android push. **Secret**. On one line: `jq -c . key.json` |
| `APNS_HOST` | leave empty | Apple's production host is the default |
| `SENTRY_DSN` | Sentry | Optional |
| `LOG_LEVEL`, `EDGE_FUNCTION_VERSION` | `info`, `1.0.0` | Optional |
| `BACKUP_REMOTE`, `BACKUP_AGE_RECIPIENT` | from §8.7 | Without them there are no backups |
| `BACKUP_S3_PROVIDER`, `BACKUP_S3_ENDPOINT`, `BACKUP_S3_REGION` | from §8.7 | |
| `BACKUP_S3_ACCESS_KEY_ID`, `BACKUP_S3_SECRET_ACCESS_KEY` | from §8.7 | **Secret** |
| `BACKUP_PING_URL` | from §8.7 | Optional, and the only thing that tells you when backups stop |

In Coolify: mark every "Secret" variable with the **Is Secret** toggle so it's masked in logs.

### 8.4 Run Database Migrations

Every deploy runs them: the `migrate` service applies whatever is new in
`backend/migrations/` and records it, and the new sidecar starts only if that worked. A
migration that fails is rolled back and named in the log of `migrate`.

Before you deploy a commit that adds a migration, take a backup by hand:

```bash
docker exec <backup container> bash backup.sh
```

To look at the ledger or the pending list, or to use `--baseline` on a database older than
the ledger, run the same script yourself. The database has no public port, so connect
through an SSH tunnel to the Postgres container's address:

```bash
# on the server: docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' <postgres container>
ssh -N -L 5433:<container address>:5432 <user>@<server> &
export PGHOST=localhost PGPORT=5433 PGUSER=postgres PGDATABASE=lociate
read -rs PGPASSWORD && export PGPASSWORD
scripts/apply-migrations.sh --dry-run
scripts/apply-migrations.sh --status
scripts/migrate-push.sh production    # lists what is pending, asks, then applies it
```

`DEPLOYMENT.md` §1.1 describes the runner, its ledger and the rules for new migrations.

Don't run the files with `psql` by hand, because the runner then has no record of them.

### 8.5 Create the Audio Storage Bucket

Migration `005_storage_bucket.sql` creates the private `loci-audio` bucket and later
migrations adjust its access rules. Check the result on the server:

```bash
docker exec <postgres container> psql -U postgres -d lociate \
  -c 'SELECT id, public, file_size_limit, allowed_mime_types FROM storage.buckets'
```

`public` must be `f`.

### 8.6 Configure Apple Auth in GoTrue

If the env vars above are set correctly, GoTrue auto-enables Apple provider. Verify by hitting:

```
GET https://api.lociate.app/auth/v1/settings
```

Should return JSON listing `apple` in `external` providers.

A fresh install is done here. Only if a server ever ran an image older than
`supabase/gotrue:v2.185.0`, check once after the update that every Apple sign-in was issued by Apple:

```sql
SELECT user_id, identity_data->>'iss' AS issuer FROM auth.identities
WHERE provider = 'apple' AND identity_data->>'iss' NOT LIKE 'https://appleid.apple.com%';
```

It has to return no rows. Treat an account it lists as taken over (`DEPLOYMENT.md` §11).

### 8.7 Backups

The database and every synced recording live on one server. The `backup` service makes one
encrypted file a day with all of both and sends it to S3-compatible storage. The aim is to
lose at most 24 hours of synced notes and to be running again within 4 hours.

Do steps 1 to 5 before the first deploy, so that the server starts with backups on:

1. On your own computer, install [age](https://age-encryption.org) and run
   `age-keygen -o lociate-backup-key.txt`. Put the file in your password manager and a copy
   somewhere offline. **Without it no backup can be read, by anyone.** It never goes on the
   server.
2. Put the public key it prints, `age1...`, in `BACKUP_AGE_RECIPIENT`.
3. Create a private bucket at a company other than the one hosting the server, with an
   access key limited to that bucket. The key has to list, read, write and delete.
4. Set the `BACKUP_S3_*` variables from the provider's S3 page, and
   `BACKUP_REMOTE=offsite:<bucket>/lociate`. `BACKUP_S3_PROVIDER` is rclone's name for the
   company, such as `Cloudflare` or `Wasabi`; `Other` works for the rest.
5. Create a check at a service like Healthchecks.io with a period of one day, and put its
   ping address in `BACKUP_PING_URL`. It alerts you when backups fail and when they stop.
6. Deploy, or redeploy a running server. The first backup runs at once, and the `backup` container turns healthy.

The container is unhealthy while backups are not configured or the newest is over 26 hours
old. Everything from the last 7 days is kept, then one a week, and nothing for longer than
28 days, because the privacy policy says that deleted data leaves the backups within 30.
Don't turn on versioning or object lock in the bucket, which would break that promise.

**Every three months, prove that a backup restores.** This restores the newest one into a
scratch database on the server, compares the row count of every table and looks for each
recording, then drops the scratch database. The key travels over SSH and is not stored:

```bash
ssh <user>@<server> docker exec -i <backup container> bash restore.sh --check < lociate-backup-key.txt
```

The last line has to be `ok: this backup can be restored`. Write down the date.

### 8.8 Restore

Use this when the data is lost or damaged. It also takes the server back to the time of the
backup, so for one bad migration a new migration is the better fix. Notes synced after the
backup stay on the phones that hold them, but the server no longer has them.

If the server itself is gone, first deploy a new one as in §8.2 with the variables from your
password manager, the same `JWT_SECRET` and `ANON_KEY` above all.

1. Pick a backup by the time in its name. The newest one can be the new server's backup of
   its own empty database:

   ```bash
   docker exec <backup container> sh -c 'rclone lsf "$BACKUP_REMOTE"'
   ```

2. Restore it next to the live database. This changes nothing that is in use, and stops if
   any table comes back with a different number of rows:

   ```bash
   ssh <user>@<server> docker exec -i <backup container> bash restore.sh \
     --db lociate_restored --storage-dir /var/lib/storage --name <backup> < lociate-backup-key.txt
   ```

3. Stop what uses the database, then swap the two:

   ```bash
   docker stop <auth> <rest> <storage> <edge-functions>
   docker exec <postgres container> psql -U postgres -d postgres \
     -c 'ALTER DATABASE lociate RENAME TO lociate_old' \
     -c 'ALTER DATABASE lociate_restored RENAME TO lociate'
   ```

4. Redeploy in Coolify. `migrate` applies whatever is newer than the backup.
5. Check `https://edge.lociate.app/api/health`, sign in on a phone, and play a synced
   recording.
6. Accounts deleted after the backup was made exist again. If `lociate_old` is readable,
   the users missing from it are the ones to delete again.
7. When everything is right, remove the old data with
   `docker exec <postgres container> dropdb -U postgres lociate_old`.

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
| `POST /api/subscription/refresh` | Apps, after signing in and after a restore |
| `POST /api/account/delete` | Apps |
| `POST /api/webhook/revenuecat` | RevenueCat, on `edge.lociate.app` |
| `POST /api/digest/run` | You, with `INTERNAL_JOB_TOKEN` |
| `GET /api/health` | Uptime monitor. 503 when a dependency is down; with `INTERNAL_JOB_TOKEN` as the bearer token it says which |
| `GET /api/health/live` | Container health check. Says only that the process runs |

### 9.2 Scheduled jobs

They run inside the container, so there is no external scheduler to set up:

- the weekly digest, checked every hour and sent at 10:00 on Sunday in each user's time zone
- clean-up of old login attempts, daily
- clean-up of GoTrue's sign-in records (email and IP address) after 30 days, daily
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
- [ ] The image versions in `backend/docker-compose.prod.yml` have no open security advisory: look at the releases of `supabase/auth`, `supabase/storage`, PostgREST and Kong on GitHub, and merge what Dependabot proposes for `/backend`. These tags decide which known holes the server has
- [ ] `scripts/apply-migrations.sh --status` lists every file in `backend/migrations/` as applied
- [ ] Storage bucket `loci-audio` exists and is **private**
- [ ] RLS enabled on every table (`SELECT tablename FROM pg_tables WHERE schemaname='public' AND rowsecurity=false;` returns only `spatial_ref_sys`, which belongs to PostGIS)
- [ ] A password reset requested in the app arrives by email, and its link opens the app on the new-password screen
- [ ] The `backup` container is healthy, and `restore.sh --check` (§8.7) ended with `ok: this backup can be restored`

### iOS build
- [ ] The **TestFlight** workflow is green for the newest master commit, and the build shows up in TestFlight
- [ ] Install TestFlight build on physical device; confirm:
  - [ ] Sign in with Apple works → user row appears in Supabase `auth.users`
  - [ ] Record voice note → audio uploads to `loci-audio` bucket
  - [ ] Background geofence triggers while walking past a pinned location
  - [ ] Paywall shows all 6 products with correct localized pricing
  - [ ] A purchase with a sandbox tester (App Store Connect → Users and Access → Sandbox) completes; RevenueCat shows the event, the webhook answers 200, and `users.subscription_tier` changes

### App Store Connect
- [ ] Paid Apps Agreement **Active**, with bank and tax details (§4.0)
- [ ] All 6 subscription/IAP products: **Ready to Submit**
- [ ] Subscription review screenshots uploaded
- [ ] App Privacy questionnaire complete ([Appendix C](#appendix-c--privacy-questionnaire-answers))
- [ ] Age rating set
- [ ] 3+ screenshots per required device size
- [ ] Description, keywords, promo text filled ([Appendix A](#appendix-a--store-listing-copy))
- [ ] Privacy policy + support URLs live and reachable
- [ ] Demo account credentials entered in Review Information
- [ ] Reviewer notes explain geofence testing ("Use Simulator → Features → Location → Custom to trigger geofences")
- [ ] Version `1.0.0` exists under the app's iOS versions, and all six products are selected on its page under **In-App Purchases and Subscriptions**. Apple reviews first products only together with a version; without this step the reviewer gets a paywall that can't sell. Don't select a build, because the release workflow uploads its own and picks it
- [ ] Export compliance answered (ITSAppUsesNonExemptEncryption = false matches `Info.plist`)

### Android
The steps are in [android/PLAY_CONSOLE.md](android/PLAY_CONSOLE.md).
- [ ] The developer account is verified and has a payments profile
- [ ] App content: every item has a green tick. That includes the background location and the microphone declarations with their videos, app access with the demo account, content rating, target audience and data safety
- [ ] Six products active, each of the four subscriptions with one base plan and its 7-day `free-trial` offer
- [ ] RevenueCat shows **Valid credentials** for the Play app, a test notification has arrived, and all six products are attached to the entitlements and packages
- [ ] A license tester bought Premium Monthly from the internal track, `users.subscription_tier` changed, and three days later the order isn't refunded
- [ ] Store listing complete: texts, icon, feature graphic and at least two phone screenshots
- [ ] The closed test is finished and Google granted production access, if the account needs it
- [ ] The Play bundle from **Release - Google Play** installs from the internal track, signs in, records, and shows Play prices
- [ ] `https://lociate.app/.well-known/assetlinks.json` contains the Play App Signing fingerprint, and a shared link opens the app

### Submit
- [ ] Run **Release - App Store** with version `1.0.0` and `first_release` ticked, and approve it. This submits the build for review, so leave it until everything above it for iOS is done
- [ ] After approval, press **Release this version** in App Store Connect. Nothing goes live before you do
- [ ] Run **Release - Google Play** from `master` with the track `production` and `user_fraction` `1`, and approve it. The two stores don't have to wait for each other

### After the release
The website says that the app isn't in either store until you tell it otherwise.
- [ ] Set `PUBLIC_APP_STORE_ID` (the number in the App Store address, without `id`) and `PUBLIC_PLAY_STORE_URL` (the full Play address) in `web/wrangler.toml` and push. Set each one when that store is live; one alone works
- [ ] On `https://lociate.app`, the store buttons have replaced "Email me at launch" and open the right listing. Safari on an iPhone shows the app banner
- [ ] On a phone without the app, `https://lociate.app/open/3f2504e0-4f89-41d3-9a0c-0305e82c3301` offers the store

---

## Appendix A — Store listing copy

The listing text lives in the repository, and the App Store release workflow uploads it. Edit
the files, not the App Store Connect form, or the next release overwrites your change.

| Store | Files |
|---|---|
| App Store, text | [Lociate/fastlane/metadata/en-US](Lociate/fastlane/metadata/en-US) |
| App Store, copyright, categories and `review_information/` | [Lociate/fastlane/metadata](Lociate/fastlane/metadata) |
| Google Play | [android/fastlane/metadata/android/en-US](android/fastlane/metadata/android/en-US), pasted into Play Console by hand |

Leave each file in its folder. fastlane ignores a review or category file inside `en-US/` and
stops on a folder it doesn't know. `python3 scripts/check-store-metadata.py` checks that, the
length limits, and that no text states a price or names Apple's products on Google Play.
Before the first submission, check the contact and the demo user under `review_information/`.
The phone number and the demo password go in the `APP_REVIEW_PHONE` and `APP_REVIEW_DEMO_PASSWORD` GitHub
secrets and never in the repository, which is public; the release lane stops without either.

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
| Usage Data | Product Interaction | Yes (TelemetryDeck, with a hash of the account ID) | Yes | No | Analytics |
| Diagnostics | Crash Data | Yes, if `SENTRY_DSN` is set (Sentry, with the same hash) | Yes | No | App Functionality |
| Purchases | Purchase History | Yes (RevenueCat) | Yes | No | App Functionality |

### Tracking

**Does your app track users?** → **No**. Lociate uses no cross-app tracking, no IDFA, no ad networks.

A hash of an account ID always gives the same value, so Apple counts it as linked to the user.
`Lociate/PrivacyInfo.xcprivacy` has to say the same as this table.

### Data Security

- Encryption in transit: Yes (TLS 1.2+ with cert pinning)
- Encryption at rest: on the phone, yes. On the server, only if the VPS disk is encrypted; check with the host before you claim it
- Privacy policy URL: `https://lociate.app/privacy`

### Age Rating

Answer the questionnaire in App Store Connect and let it set the rating. No to every kind of
objectionable content, and yes to user-generated content, because household members hear each
other's notes. The site says the app isn't meant for children under 13, so if the result is
lower, set the age category override to 13+.

---

## Where to go when things break

- **TestFlight build "missing compliance"** — `ITSAppUsesNonExemptEncryption=false` in `Info.plist` is already set; re-verify before panicking.
- **Apple Sign In returns error in production** — check that `APPLE_CLIENT_ID` is `app.lociate.ios`, that the App ID has the Sign in with Apple capability, and what the `auth` container logs. `APPLE_SECRET` isn't the cause, since sign-in doesn't use it.
- **RevenueCat webhook 401s** — `REVENUECAT_WEBHOOK_SECRET` differs from the Authorization header value in RevenueCat. They must be identical (§5.7).
- **Cert pinning fails in CI but works locally** — `CERT_PIN_HASH` was captured against a different cert than the one Coolify is currently serving. Extract it again as in `DEPLOYMENT.md` §5.
- **Reviewer rejects IAP** — 90% of the time it's missing subscription review screenshots per product. See §4.5.

`DEPLOYMENT.md` §13 covers build and signing errors, §9 rollback, and §11 incidents.
