# Lociate — Launch Checklist

A tickable operational checklist for every portal, console, and secret that must be configured before iOS + Android can ship. Each item maps to a specific env var, GitHub secret, or dashboard setting.

**Companion docs** (read first if you haven't):
- `LAUNCH_RUNBOOK.md` — narrative walkthrough, App Store copy, Coolify deploy
- `DEPLOYMENT.md` — Fastlane Match, cert pinning, PowerShell secret loaders

This file is the **skimmable summary**. If an item is in `LAUNCH_RUNBOOK.md`, the link is here but the body is there.

---

## Legend

- [ ] Not done
- [x] Done
- **⚠️ Blocker** — app cannot build or run without this
- **🔶 Feature-gated** — app runs but a feature is disabled
- **ℹ️ Manual** — happens outside the repo (portal/console/dashboard)

---

## 1. Shared secrets (both platforms + backend)

| Secret | Where it lives | Source | Used by |
|---|---|---|---|
| `SUPABASE_URL` | GH Actions secret, `BuildSecrets.swift`, `android/local.properties`, `backend/.env` | Supabase self-host (Coolify) | iOS, Android, edge fns |
| `SUPABASE_ANON_KEY` | same | Supabase dashboard | iOS, Android |
| `SUPABASE_SERVICE_ROLE_KEY` | `backend/.env` + edge fn env only — **never** in a client | Supabase dashboard | edge fns only |
| `JWT_SECRET` | `backend/.env` | Generated (`openssl rand -hex 32`) during Supabase init | Supabase, edge fns |
| `REQUEST_SIGNING_KEY` | iOS `BuildSecrets.swift`, Android `local.properties` (**TODO, see §4**), `backend/.env` | Generate: `openssl rand -hex 32` | iOS, Android, edge fns |
| `CERT_PIN_HASH` | iOS `BuildSecrets.swift`, Android `CertificatePinning.kt` (**TODO, see §4**) | Extract from prod TLS cert (see §9) | iOS, Android |
| `CERT_BACKUP_PIN_HASH` | same (optional; defaults to Let's Encrypt ISRG Root X1 intermediate) | Intermediate CA cert | iOS, Android |

- [ ] **⚠️** All values above generated and stored in a password manager / secrets vault
- [ ] All values written into GitHub Actions secrets (Repository → Settings → Secrets → Actions)

---

## 2. iOS — Apple ecosystem (**ℹ️ Manual**, see LAUNCH_RUNBOOK.md §2–4)

- [ ] **⚠️** Apple Developer Program membership active ($99/yr)
- [ ] **⚠️** App ID `app.lociate.ios` registered with capabilities: Sign In With Apple, Push, App Groups, Associated Domains
- [ ] **⚠️** Services ID created for Sign In With Apple (needed for backend `APPLE_SECRET`)
- [ ] **⚠️** APNs Auth Key (`.p8`) generated and downloaded (used for push via edge fns)
- [ ] **⚠️** Fastlane Match private repo created; `MATCH_GIT_URL`, `MATCH_PASSWORD` set as GH secrets
- [ ] **⚠️** App Store Connect API Key (`.p8` + key ID + issuer ID) → GH secrets `APP_STORE_CONNECT_API_KEY_*`
- [ ] App record created in App Store Connect with Bundle ID `app.lociate.ios`
- [ ] Subscription group + two products created: Premium (`app.lociate.premium.monthly`), Family (`app.lociate.family.monthly`)
- [ ] 🔶 TestFlight internal testing group configured
- [ ] App privacy questionnaire answered (see LAUNCH_RUNBOOK.md Appendix C)

---

---

## 2b. Store listing assets (**ℹ️ Manual**, US-204)

Text metadata is committed and length-validated by
`scripts/check-store-metadata.py` (run it before every submission). Screenshots
cannot be generated in CI and are the remaining manual work.

### Blocking before submission

- [ ] **⚠️** Replace the placeholder in
      `Lociate/fastlane/metadata/en-US/review_information/demo_password.txt` —
      the check warns about this, and shipping it leaves the reviewer at a dead end
- [ ] **⚠️** Demo account created and seeded with several loci **and one household**,
      so Family sharing is reviewable without the reviewer creating a second account
- [ ] **⚠️** App Store screenshots: 6.7" (1290×2796) and 6.5" (1284×2778), 3–10 each.
      iPad 12.9" only if the iPad listing is enabled.
- [ ] **⚠️** Play Store: feature graphic 1024×500, phone screenshots 2–8
      (min 320px on the short edge), 512×512 icon — generated at
      `Lociate/fastlane/metadata/store-assets/play-store-icon-512.png`

### Screenshot capture procedure

Repeatable so a rebuild does not mean re-improvising:

```bash
# 1. Boot the required simulators
xcrun simctl boot "iPhone 15 Pro Max"     # 6.7"
xcrun simctl boot "iPhone 14 Plus"        # 6.5"

# 2. Seed demo content so every screen has something to show. The seed uses the
#    same fixtures as backend/migrations/seed.sql.
xcodebuild -project Lociate/Lociate.xcodeproj -scheme Lociate \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro Max' \
  -testPlan Screenshots test

# 3. Capture, in this order — the listing tells a story
xcrun simctl io booted screenshot 01-map.png        # map with colour-coded pins
xcrun simctl io booted screenshot 02-recording.png  # recording in progress
xcrun simctl io booted screenshot 03-detail.png     # locus detail + transcription
xcrun simctl io booted screenshot 04-list.png       # list with category filters
xcrun simctl io booted screenshot 05-family.png     # household members
```

- [ ] Screenshots contain no real personal data — use the demo account only
- [ ] Status bar shows a clean time and full battery (`xcrun simctl status_bar`)
- [ ] Notification screenshot shows a proximity alert, since that is the feature the
      description leads with

### Data safety / privacy answers

- [ ] Play Data safety form answered to match `Lociate/PrivacyInfo.xcprivacy` and
      App Store privacy answers. All three must agree — Apple and Google both
      compare declarations against observed behaviour:
      - Location (precise): collected, linked, **not** shared, app functionality
      - Audio: collected, linked, not shared, app functionality
      - Email + name: collected, linked, not shared, account management
      - App activity: collected, **not** linked, analytics
      - Crash logs: collected, not linked, diagnostics
- [ ] Data deletion URL provided (Play requires one): `https://lociate.app/support`
- [ ] "Data is encrypted in transit" — yes; "users can request deletion" — yes
      (Settings → Delete Account, backed by the `account/delete` edge function)

## 3. Android — Google ecosystem (**ℹ️ Manual**)

- [ ] **⚠️** Google Play Developer account created ($25 one-time)
- [ ] **⚠️** App created in Play Console with package name `app.lociate.android`
- [ ] **⚠️** Upload keystore generated locally:
      ```
      keytool -genkey -v -keystore upload-keystore.jks -keyalg RSA \
        -keysize 2048 -validity 10000 -alias upload
      ```
      then base64-encode and store as GH secret `ANDROID_KEYSTORE_BASE64`; also set
      `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
- [ ] **⚠️** Google Play service account JSON created (for API uploads from CI) → GH secret `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`
- [ ] **⚠️** Google Maps SDK for Android API key created in Google Cloud Console, restricted to package name + SHA-1 fingerprint → GH secret `MAPS_API_KEY`
- [ ] **⚠️** Google Play Billing products configured matching iOS SKUs (`app.lociate.premium.monthly`, `app.lociate.family.monthly`)
- [ ] **⚠️** Firebase project created and the Android app registered with package
      `app.lociate.android` (US-197). Download `google-services.json` to
      `android/google-services.json` — gitignored; see
      `android/google-services.json.example`. Without it the build still succeeds
      and `BuildConfig.FCM_ENABLED` is false, so remote push is skipped.
- [ ] **⚠️** Firebase service-account key generated (Project settings → Service
      accounts) and pasted into `backend/.env` as `FCM_SERVICE_ACCOUNT_JSON` —
      the edge functions need it to send via FCM HTTP v1
- [ ] App signing by Google Play enabled (Play App Signing)
- [ ] 🔶 Internal testing track populated with tester emails

---

## 4. Known gaps / hardening items

Open items from the 2026-07 production-readiness audit. Each maps to a
story in `prd.json` (US-185 onward) with the full finding in its `notes`.

This section is generated — run `python3 scripts/sync-launch-checklist.py` after
changing a story's status.

### Resolved (46)

- [x] **US-185** — iOS: restore Xcode project source membership for all 104 Swift files
- [x] **US-186** — iOS: add SPM package dependencies (supabase-swift, RevenueCat, TelemetryDeck)
- [x] **US-187** — iOS: add the widget extension target so the Premium widget actually ships
- [x] **US-188** — iOS: add unit-test target and shared xcscheme so tests and CI can run
- [x] **US-189** — Android: commit the Gradle wrapper so `./gradlew` exists
- [x] **US-190** — Android: define the MAPS_API_KEY manifest placeholder
- [x] **US-191** — Android: generate launcher icon resources
- [x] **US-192** — Android: add androidTest source set and the missing HiltTestRunner
- [x] **US-193** — CI: fix workflow triggers so pipelines actually run on this repository
- [x] **US-194** — Android: implement real sync upload in SyncWorker (currently silent data loss)
- [x] **US-195** — iOS: register for remote notifications and persist the APNs token
- [x] **US-196** — Edge functions: implement real APNs HTTP/2 delivery
- [x] **US-197** — Android: add FCM push so Android has parity with iOS notifications
- [x] **US-198** — iOS: activate TelemetryDeck instead of the commented-out no-op
- [x] **US-199** — Add crash and error reporting across clients and edge functions
- [x] **US-200** — iOS: add PrivacyInfo.xcprivacy privacy manifest
- [x] **US-201** — iOS: ship a real App Store icon set
- [x] **US-202** — iOS: use production aps-environment for Release builds
- [x] **US-203** — Fix deep-link association files for both platforms
- [x] **US-204** — Complete App Store and Play Store listing metadata
- [x] **US-205** — iOS: unit tests for the critical services
- [x] **US-206** — Edge functions: create the vitest suite the test script already assumes
- [x] **US-207** — Backend: automated RLS cross-tenant isolation test
- [x] **US-208** — Android: unit tests for sync, geofencing, billing, and persistence
- [x] **US-209** — Android: instrumented smoke test for the core record-to-list flow
- [x] **US-210** — Remove the stale Loci/ directory and harden secret hygiene
- [x] **US-211** — iOS: localization catalog and migration of hardcoded strings
- [x] **US-212** — Android: biometric app lock for parity with iOS
- [x] **US-213** — Android: Glance widget for parity with the iOS Premium widget
- [x] **US-214** — Backend: idempotent migration runner with applied-version tracking
- [x] **US-215** — Operability: deep health checks, container healthcheck, and structured logs
- [x] **US-216** — Android: AI categorization and security audit log parity
- [x] **US-217** — Reconcile launch documentation with the audited state of the repository
- [x] **US-218** — Fix RLS infinite recursion that broke every authenticated read of loci
- [x] **US-219** — Android: nothing ever registered geofences, so proximity notifications never worked
- [x] **US-220** — SwiftLint gated nothing until it ran, then failed with 93 violations
- [x] **US-221** — Android CI failed at Gradle configuration time, and local.properties was never read
- [x] **US-222** — Secret scanners flagged four false positives and two real password literals
- [x] **US-223** — The iOS build and the Android Kotlin compile had never actually run
- [x] **US-224** — The iOS build reached xcodebuild and failed on a floating dependency that needs Swift 6
- [x] **US-225** — The Android app built for the first time; 3 of 84 unit tests then failed
- [x] **US-226** — The app's own Swift code compiled for the first time and had 3 errors
- [x] **US-227** — Three synchronous reads of an async session, one hiding a privilege-display bug
- [x] **US-228** — The Services layer's first compile: 12 errors across 6 files
- [x] **US-229** — The iOS build went green, and the unit tests immediately found a launch crash
- [x] **US-230** — The iOS unit tests ran for the first time: 43 passed, 11 failed on Keychain access

### Still open (112) — resolve or explicitly defer before launch

- [ ] **US-231** — Restrict which profile columns a signed-in user may write
- [ ] **US-232** — Restrict database functions to the roles that need them
- [ ] **US-233** — Tighten household membership and audio storage policies
- [ ] **US-234** — Leaving or being removed from a household doesn't end sharing
- [ ] **US-235** — Household creation is rejected by RLS on iOS
- [ ] **US-236** — Server returns geography as WKB hex, which clients parse to 0,0
- [ ] **US-237** — Deletions don't propagate, and updated_at is trusted from client clocks
- [ ] **US-238** — Free-tier trigger blocks edits at the cap and is bypassed by un-archiving
- [ ] **US-239** — Profile creation leaks email addresses to household members
- [ ] **US-240** — Request signing breaks account deletion in production for every client, and the shared key ships inside the apps
- [ ] **US-241** — RevenueCat subscription state never reaches the server
- [ ] **US-242** — Require internal authentication on scheduled-job endpoints
- [ ] **US-243** — Nightly AI summary clusters notes across a continent, duplicates itself every night, and sends transcriptions to Anthropic without disclosure
- [ ] **US-244** — Account deletion can strand the auth user permanently and doesn't clean every store
- [ ] **US-245** — Push is unconfigurable in production and the promised household-share push doesn't exist
- [ ] **US-246** — Sidecar operational gaps: no graceful shutdown, one-way Redis failover, raw IPs and unredacted error objects in logs
- [ ] **US-247** — No API contract, dead endpoints, and backend tests that hide real privileges
- [ ] **US-248** — Backend compose stack cannot boot or authenticate: Kong keys are literal placeholders, a healthcheck can never pass, and the DB image has no Supabase roles or schemas
- [ ] **US-249** — Brute-force protection is decorative, and production auth has no email delivery or verification
- [ ] **US-250** — No backup, restore, or rollback path for the only copy of users' recordings
- [ ] **US-251** — Production compose drops push, crash-reporting and log settings, and the runbook deploys the dev compose file
- [ ] **US-252** — Home page publishes testimonials and a 5-star aggregateRating for an app that has no App Store listing
- [ ] **US-253** — Privacy policy omits Anthropic, Sentry, push and speech services, and makes statements the code contradicts
- [ ] **US-254** — Every download and review link is dead, and the smart banner still says APPSTORE_ID
- [ ] **US-255** — Support contact form posts to an endpoint that does not exist
- [ ] **US-256** — Fallback pages for /open/<id> and /locus/<id> return 404, and the /open script builds an invalid app URL
- [ ] **US-257** — Site sends no security headers and no caching policy for hashed assets
- [ ] **US-258** — Missing OG image, touch icon and 404 page; sitemap lists a noindex page; invalid structured data
- [ ] **US-259** — Marketing site is the generic SaaS template the craft floor rejects and never shows the product
- [ ] **US-260** — Site, FAQ and store copy promise behaviour the product does not have
- [ ] **US-261** — Public repo runs pull_request jobs on a persistent self-hosted Mac, so a fork PR can execute code on it
- [ ] **US-262** — iOS CI and release pipelines cannot run: retired macos-14 image, missing Xcode 15.4, and a secrets script that breaks on macOS
- [ ] **US-263** — No signed release can be produced on either platform: Android has no signingConfig, iOS match skips the widget and signing is Automatic with an empty team
- [ ] **US-264** — Crash reporting, request signing and FCM are never passed into release builds
- [ ] **US-265** — Workflow inputs are interpolated straight into shell scripts that hold signing secrets
- [ ] **US-266** — Versioning is unreliable: three iOS workflows use independent run numbers, agvtool has no versioning system, and one click auto-releases to the public
- [ ] **US-267** — No web deployment pipeline, no Pages config, and CI would publish placeholder association files
- [ ] **US-268** — No vulnerability reporting policy, dependency updates, code scanning, code owners or token restrictions
- [ ] **US-269** — Android lint gate is fake: ktlint isn't installed and its failure is swallowed; instrumented tests never run
- [ ] **US-270** — End-of-life runtime and vulnerable dependencies: Node 20 everywhere, Astro 4, and iOS packages never locked
- [ ] **US-271** — Operator docs give wrong triggers, wrong secret names and a wrong API-key format
- [ ] **US-272** — Recording runs off the main thread, so its timers never fire and SwiftData's main context is mutated from a background thread
- [ ] **US-273** — Users who sign in still appear signed out, sessions are not restored, and Settings Sign Out does not sign out
- [ ] **US-274** — Certificate pinning rejects every connection for non RSA-2048 keys, and the default backup pin can never match
- [ ] **US-275** — Finishing onboarding leaves a blank screen, because UserDefaults-backed properties are not observed
- [ ] **US-276** — Clear Cache can delete every recording if its database read fails, and a store that fails to open crashes every launch
- [ ] **US-277** — Session and audio keys cannot be read while the phone is locked, so background work will fail
- [ ] **US-278** — The security log is always empty, and analytics counts security events as app launches while sending email hashes
- [ ] **US-279** — Deleting a note from the detail screen destroys its audio but keeps the note; edits are never saved
- [ ] **US-280** — Proximity alerts never fire: GeofenceManager's loci provider and entry handler are never set
- [ ] **US-281** — Alerts are off by default, the shown quiet hours are not applied, and the Archive action does nothing
- [ ] **US-282** — Onboarding never requests Always location, which background geofences need, and its privacy copy is wrong
- [ ] **US-283** — Notes are pinned to a stale location, or to 0,0 when there is no fix
- [ ] **US-284** — In-place audio encryption can lose recordings, breaks fallback transcription and fails silently
- [ ] **US-285** — Recordings are not protected from interruptions, and last words and long notes are lost
- [ ] **US-286** — Downloaded loci land at 0,0, and remote edits never apply
- [ ] **US-287** — Edits and deletes never sync, deleted notes come back, and local edits can be overwritten
- [ ] **US-288** — Recordings never reach the server, and downloaded audio could not be played
- [ ] **US-289** — Cloud sync never runs on iOS and has no Premium gate
- [ ] **US-290** — Household create, join and invite all fail against the real backend
- [ ] **US-291** — Sharing an existing note from Edit or the context menu shares it with nobody, and shared notes lose their author
- [ ] **US-292** — Both account-deletion paths fail, and one tells the user it worked
- [ ] **US-293** — Purchases are not tied to the account, and paying users can be blocked at 10 notes
- [ ] **US-294** — Tier limits are not enforced or explained: hitting the cap does nothing, and AI and search are free
- [ ] **US-295** — The paywall lacks auto-renew disclosure and states prices, discounts and trials it cannot back up
- [ ] **US-296** — Turning on Face ID lock has no usage description, and Export hands the user unplayable files
- [ ] **US-297** — Password reset and email confirmation links go nowhere, and email sign-ups expose their address to family
- [ ] **US-298** — Biometric lock and app-switcher cover do not cover sheets
- [ ] **US-299** — Archived notes cannot be found or restored, and the notification Archive action does nothing
- [ ] **US-300** — List contents go stale after create and delete, and search covers only loaded pages
- [ ] **US-301** — Deep links push twice, ignore the current tab and reopen after Back
- [ ] **US-302** — The visual design is the stock blue and indigo template, with two token systems and three chip components
- [ ] **US-303** — Icon-only controls lack VoiceOver labels and several targets are under 44pt
- [ ] **US-304** — Screens clip at large text sizes, and category colours fail contrast
- [ ] **US-305** — Widget data goes stale, has no localized strings or colours, and exposes a non-working shortcut
- [ ] **US-306** — Finished-looking screens are never shown, and Settings has duplicate or silent actions
- [ ] **US-307** — Count strings have no plural forms and some text bypasses localization
- [ ] **US-308** — There are no tests for sync, sharing, auth or recording, and nothing checks the client-server contract
- [ ] **US-309** — Android module does not compile: static SupabaseClientProvider use, wrong auth API, unqualified Context in Hilt graph
- [ ] **US-310** — local.properties is never read, and a release-only Maps key check runs at configuration time for every build
- [ ] **US-311** — Hilt workers cannot be instantiated: no HiltWorkerFactory, so sync and geofence registration never run
- [ ] **US-312** — Authentication is a dead end: sign-in never calls AuthRepository; no sign-up, reset, sign-out or session restore
- [ ] **US-313** — Session tokens are stored in plain SharedPreferences while the secure token keys are never written
- [ ] **US-314** — No runtime permission is ever requested, and tapping Record without the mic permission crashes
- [ ] **US-315** — Onboarding is unreachable and does not cover permissions or a first note
- [ ] **US-316** — Room schemas are not committed, so the migration test cannot run and future migrations are unprotected
- [ ] **US-317** — Saving can silently do nothing or pin the note to a stale place
- [ ] **US-318** — Recording is not protected: no foreground service, and back navigation leaves the microphone running
- [ ] **US-319** — Speech recognition is effectively unavailable on Android 11+, may be cloud-based, and drops text
- [ ] **US-320** — Geofences notify at the wrong time and are never removed or rotated
- [ ] **US-321** — Post-recording sheet hides the transcript, playback, location and suggested category, and has no Share with family toggle
- [ ] **US-322** — Notification taps, App Links and widget taps are ignored by MainActivity
- [ ] **US-323** — Biometric lock discards navigation and in-progress work each time the app is backgrounded
- [ ] **US-324** — Sync payload does not match public.loci: every Android upload and download fails
- [ ] **US-325** — Sync is upload-only and loses changes: no download, edits not flagged, deletes resurrect, no audio download
- [ ] **US-326** — Household create and join cannot succeed against the schema or RLS, and edge invite routes are unused
- [ ] **US-327** — Household members screen shows Remove to every member, never offers Leave, and Leave can be cancelled by its own navigation
- [ ] **US-328** — Purchases unlock nothing: tier is never persisted, never sent to the server, and tier gates have no callers
- [ ] **US-329** — Dependency and SDK levels are likely below Google Play's current submission minimums
- [ ] **US-330** — No in-app account deletion or data export, and edge request signing would fail behind Kong
- [ ] **US-331** — Queued FCM tokens are not flushed when a session or network returns
- [ ] **US-332** — Certificate pins apply to *.supabase.co, but production is api.lociate.app, so pinning never takes effect
- [ ] **US-333** — Swipe-to-archive never archives and Undo does nothing
- [ ] **US-334** — Detail screen: Edit is dead, delete is instant and leaves audio behind, resume restarts the clip, and a missing note shows a blank page
- [ ] **US-335** — Settings is mostly decorative: hard-coded Guest/Free account, a no-op Proximity Alerts toggle, and dead Data Management and About rows
- [ ] **US-336** — Map has no current-location dot, recentre button, clustering, map style or attribution, opens on the wrong place, and its search button overlaps the filter chips
- [ ] **US-337** — Search shows nothing for no results or short queries, and the list lacks sorting, sections, bulk actions and manual sync
- [ ] **US-338** — Widget is always locked or stale
- [ ] **US-339** — About 130 user-facing strings are hard-coded in Compose and services; most of strings.xml is unused
- [ ] **US-340** — TalkBack cannot name the record button; settings switches are unlabeled, and brand colours fail WCAG contrast
- [ ] **US-341** — System-bar insets are applied twice, the keyboard covers form fields, and dark mode starts on a white window
- [ ] **US-342** — No Android test covers a screen, ViewModel or navigation route, which is how dead buttons passed as done

> **What this audit found.** The previous version of this section listed two open
> gaps and implied everything else was shippable. In fact neither app could build
> and the backend's core read path did not work:
>
> - **iOS could not compile.** 72 of 104 Swift files had no target membership, and
>   the project declared zero SPM packages while sources imported `Supabase` and
>   `RevenueCat`. There was no widget target, no test target, and no shared scheme —
>   so every `xcodebuild -scheme Lociate` call in CI and Fastlane had nothing to
>   resolve. (US-185–188)
> - **Android could not configure.** `settings.gradle.kts` used `dependencyResolution`
>   instead of `dependencyResolutionManagement`, so Gradle could not evaluate the
>   settings file at all. There was no Gradle wrapper, no launcher icons, and the
>   `MAPS_API_KEY` manifest placeholder was undefined. (US-189–192)
> - **Every authenticated read of `loci` failed.** The `household_members` SELECT
>   policy filtered that table by a subquery over itself, and `loci_select_shared`
>   depends on it — PostgreSQL aborted with "infinite recursion detected in policy".
>   (US-218)
> - **CI had never run.** Every workflow triggered on `develop`/`main`; this
>   repository's default branch is `master`. (US-193)
> - **Android sync discarded data.** `SyncWorker` marked every pending locus SYNCED
>   without uploading anything. (US-194)
> - **Push was unwired end to end.** Nothing on iOS ever called
>   `registerForRemoteNotifications()`, and the server-side sender was a
>   `console.log`. (US-195, US-196)
>
> Treat "the checklist says done" as a claim to verify, not evidence.

---

## 5. Backend — Supabase + edge functions (**ℹ️ Manual** on Coolify)

See LAUNCH_RUNBOOK.md §8–9 for the full Coolify walkthrough. Checklist summary:

- [ ] **⚠️** Coolify VPS provisioned (Contabo or equivalent), DNS pointed at it
- [ ] **⚠️** Supabase stack deployed (Postgres + GoTrue + PostgREST + Storage + Kong)
- [ ] **⚠️** All migrations applied via `scripts/apply-migrations.sh` (US-214 — tracks each file's checksum in `public.schema_migrations`, applies only what is pending, and is safe to re-run). Use `--dry-run` first, and `--baseline` on a database provisioned before the runner existed.
- [ ] **⚠️** `010_fix_rls_recursion.sql` applied — without it every authenticated read of `loci` fails with "infinite recursion detected in policy" (US-218)
- [ ] **⚠️** PostGIS extension enabled (`CREATE EXTENSION postgis;`)
- [ ] **⚠️** Audio storage bucket created (`005_storage_bucket.sql` handles this on fresh DB)
- [ ] **⚠️** Edge functions sidecar deployed with `backend/.env` populated:
  - `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY`
  - `ANTHROPIC_API_KEY` (for `analyze-loci`)
  - `REVENUECAT_WEBHOOK_SECRET`
  - `APPLE_SECRET` (Sign In With Apple client secret JWT)
  - `REQUEST_SIGNING_KEY` (shared with mobile)
  - `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_TOPIC` (US-196)
  - `FCM_SERVICE_ACCOUNT_JSON` (US-197)
  - `SENTRY_DSN`, `LOG_LEVEL` (US-199, US-215)
- [ ] **⚠️** TLS cert issued (Let's Encrypt via Coolify) — needed before extracting pins in §9
- [ ] 🔶 Redis container healthy (used by `auth-rate-limit` middleware persistence)
- [ ] RevenueCat webhook endpoint registered in RevenueCat dashboard → `https://<edge-fns>/webhooks/revenuecat`

---

---

## 5b. Observability (US-215)

- [ ] **⚠️** Uptime monitor pointed at `https://<EDGE_DOMAIN>/api/health` — expects
      HTTP **200**. The endpoint returns **503** when Postgres, Storage, Auth, or
      Redis is unreachable, so a plain "is it up" check on the root domain would
      miss a degraded backend entirely.
      - Check interval: 60s, alert after 2 consecutive failures
      - Suggested free options: Better Stack, Healthchecks.io, UptimeRobot
- [ ] Alert routed somewhere a human sees out of hours (not just email)
- [ ] Coolify log drain configured, or `docker logs` retention raised — every log
      line is single-line JSON with `level`, `msg`, `time`, `service`, and a
      `requestId` that is echoed to clients in `X-Request-Id`, so a user-reported
      failure can be traced to its exact request
- [ ] `LOG_LEVEL` set (`info` in production; `debug` only while diagnosing)
- [ ] Confirm the container healthcheck passes after deploy:
      `docker compose -f docker-compose.prod.yml ps` shows edge-functions as
      `healthy`
- [ ] Confirm cron outcomes appear in logs — `{"msg":"cron completed","job":"..."}`
      for `analyze-loci` (02:00), `push-digest` (Sun 10:00), and
      `cleanup-login-attempts` (03:00)

> The compose healthcheck previously ran `curl -f http://localhost:3000/health`,
> which failed on two counts: `node:20-alpine` ships no curl, and the route is
> `/api/health`. The container was permanently unhealthy, so with `restart: always`
> it restart-looped and Traefik never routed to it. Now `node healthcheck.mjs`,
> declared in both the Dockerfile and compose.

## 6. Third-party dashboards (**ℹ️ Manual**)

- [ ] **RevenueCat** — project created, Apple + Google entitlements + offerings configured; **Apple API key** copied into GH secret `REVENUECAT_API_KEY`. (LAUNCH_RUNBOOK.md §5)
- [ ] **TelemetryDeck** — app created; App ID → GH secret `TELEMETRYDECK_APP_ID`. (LAUNCH_RUNBOOK.md §6)
- [ ] **Anthropic** — API key for `analyze-loci` edge function → `backend/.env` `ANTHROPIC_API_KEY`
- [ ] **Sentry** (US-199) — project created for each surface; DSNs into
      `SENTRY_DSN` (GH secret for iOS/Android builds, `backend/.env` for edge).
      An empty DSN disables reporting cleanly, so this is feature-gated, not a
      blocker — but shipping without it means a launch-day crash loop is invisible
      until store reviews arrive.
- [ ] **Cloudflare Pages** — `web/` project connected to repo for marketing site auto-deploy

---

## 7. GitHub Actions secrets — full reference

Confirm all of the following are set under Repo → Settings → Secrets and variables → Actions.

**iOS (release.yml, testflight.yml)**
- [ ] `MATCH_GIT_URL`, `MATCH_PASSWORD`, `MATCH_GIT_BASIC_AUTHORIZATION`
- [ ] `APP_STORE_CONNECT_API_KEY_ID`, `APP_STORE_CONNECT_API_ISSUER_ID`, `APP_STORE_CONNECT_API_KEY_CONTENT`
- [ ] `APPLE_TEAM_ID`
- [ ] `SUPABASE_URL`, `SUPABASE_ANON_KEY`
- [ ] `REVENUECAT_API_KEY`
- [ ] `TELEMETRYDECK_APP_ID`
- [ ] `CERT_PIN_HASH` (optionally `CERT_BACKUP_PIN_HASH`)
- [ ] `REQUEST_SIGNING_KEY`
- [ ] `SENTRY_DSN` (optional — empty disables crash reporting)

**Android (android-release.yml)**
- [ ] `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`
- [ ] `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`
- [ ] `SUPABASE_URL`, `SUPABASE_ANON_KEY` (shared with iOS)
- [ ] `MAPS_API_KEY`
- [ ] `CERT_PIN_HASH`, `CERT_BACKUP_PIN_HASH` (shared with iOS; optional — empty disables pinning)
- [ ] `REQUEST_SIGNING_KEY` (shared with iOS + edge fns; optional — empty disables signing)
- [ ] `SENTRY_DSN` (shared with iOS; optional)
- [ ] `GOOGLE_SERVICES_JSON` — base64 of `google-services.json`, decoded in CI to
      `android/google-services.json` (US-197)

**Backend / infra**
- [ ] `ANTHROPIC_API_KEY`
- [ ] `REVENUECAT_WEBHOOK_SECRET`
- [ ] `APPLE_SECRET`
- [ ] `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID` (US-196 — without these the
      weekly digest and household-share pushes silently deliver nothing)
- [ ] `FCM_SERVICE_ACCOUNT_JSON` (US-197 — same, for Android)
- [ ] `SENTRY_DSN` (US-199)
- [ ] Any Coolify deploy tokens used by `deploy.yml`

---

---

## 7b. Branch protection — required checks (**ℹ️ Manual**)

Until this is configured, CI runs but nothing enforces it. Repo → Settings →
Branches → add a rule for `master`:

- [ ] Require a pull request before merging
- [ ] Require status checks to pass, with these checks selected (all from `ci.yml`
      and `android-ci.yml`, which trigger on `pull_request` into `master`):
  - [ ] `Xcode Project Up To Date` — fails if `project.pbxproj` drifts from the
        source tree (this drift is what made the app uncompilable; see US-185)
  - [ ] `SwiftLint`
  - [ ] `Build (iOS Simulator)`
  - [ ] `Unit Tests`
  - [ ] `Edge Functions — Typecheck & Test`
  - [ ] `Backend — Migrations & RLS Isolation` — the cross-tenant isolation proof
  - [ ] `Secret Scan`
  - [ ] `Build Marketing Site`
  - [ ] `Lint & Static Analysis` (Android)
  - [ ] `Build & Test` (Android)
- [ ] Require branches to be up to date before merging
- [ ] Do not allow bypassing the above settings

> Workflow triggers previously referenced `develop` and `main`, neither of which
> exists in this repository — its default branch is `master` — so no workflow had
> ever gated a change. Fixed in US-193.

## 8. Local dev quickstart (for new contributors)

```bash
# iOS
cp Lociate/Configuration/BuildSecrets.swift.example Lociate/Configuration/BuildSecrets.swift
# then edit BuildSecrets.swift with local Supabase URL + anon key

# Android
cp android/local.properties.example android/local.properties
# then edit local.properties with SUPABASE_URL, SUPABASE_ANON_KEY, MAPS_API_KEY

# Backend
cp backend/.env.example backend/.env
# populate, then:
cd backend && docker compose up -d
```

To regenerate secret files from env vars (mirrors what CI does):

```bash
export SUPABASE_URL=... SUPABASE_ANON_KEY=... REVENUECAT_API_KEY=... \
       TELEMETRYDECK_APP_ID=... CERT_PIN_HASH=... MAPS_API_KEY=...
bash scripts/generate-secrets.sh --all
```

---

## 9. Extracting certificate pin hashes (reference)

Run against your **production** Supabase host after TLS is issued:

```bash
HOST="your-project.supabase.co"   # or your self-hosted domain
openssl s_client -connect "$HOST:443" -servername "$HOST" </dev/null 2>/dev/null \
  | openssl x509 -pubkey -noout \
  | openssl pkey -pubin -outform DER \
  | openssl dgst -sha256 -binary \
  | base64
```

Use that value for `CERT_PIN_HASH`. For the backup pin, re-run against the intermediate CA cert (export the chain with `openssl s_client -showcerts`).

---

---

## 9b. Deep links — verification (**ℹ️ Manual**, US-203)

The AASA file previously contained the literal placeholder `TEAM_ID`, and no
`assetlinks.json` existed at all, so universal links were broken on iOS and absent
on Android. Both files are now generated at build time by
`web/scripts/generate-association-files.mjs`.

- [ ] **⚠️** `APPLE_TEAM_ID` set in the Cloudflare Pages project (build fails
      without it in production, by design)
- [ ] **⚠️** `ANDROID_SHA256_CERT_FP` set to the **Play App Signing** SHA-256
      fingerprint — not the local upload keystore, since Play re-signs the bundle
      (Play Console → Setup → App signing)
- [ ] Verify both files are served as `application/json` with no redirect:
      ```
      curl -sI https://lociate.app/.well-known/apple-app-site-association | grep -i content-type
      curl -sI https://lociate.app/.well-known/assetlinks.json | grep -i content-type
      ```
      (`web/public/_headers` sets this; Cloudflare Pages honours it.)
- [ ] iOS: confirm Apple's CDN has picked up the file —
      `curl -s "https://app-site-association.cdn-apple.com/a/v1/lociate.app"`
- [ ] iOS: on device, tapping `https://lociate.app/locus/<uuid>` opens the app
      rather than Safari
- [ ] Android: `adb shell pm get-app-links app.lociate.android` reports
      `verified` for both hosts
- [ ] Custom scheme still works from the widget:
      `xcrun simctl openurl booted "lociate://locus/<uuid>"` and
      `adb shell am start -a android.intent.action.VIEW -d "lociate://locus/<uuid>"`
- [ ] Associated Domains capability enabled on the App ID (§2) — without it iOS
      never fetches the AASA file

## 10. Go/no-go gate

Before flipping the App Store / Play Store listings to **Ready for Review**:

1. Every box in §1, §2, §3, §5, §6, §7, §7b, §9b is ticked.
2. **CI is green on `master`** — not merely configured. Branch protection (§7b) must
   list the checks as required; until then CI runs but nothing enforces it. Prior to
   US-193 no workflow had ever executed against this repository, so a green badge is
   only meaningful after the trigger fix.
3. Every item in §4 is resolved or explicitly deferred with a tracked issue, and the
   deferral is recorded in `prd.json`.
4. `scripts/apply-migrations.sh --status` on the production database lists every
   migration through `010_fix_rls_recursion.sql`. Without 010, every authenticated
   read of `loci` fails.
5. A real device has been verified end to end on both platforms: record → save →
   leave → return → proximity notification → open from the notification.

**Tier-parity caveat.** The pricing table in `CLAUDE.md` advertises the widget, AI
categorization, and biometric lock. On Android those are US-212, US-213, and US-216,
all still open — so either ship them, or adjust the Play Store listing and the
Android paywall copy so Android users are not sold features the build does not have.
