# Lociate — Launch Checklist

A tickable operational checklist for every portal, console, and secret that must be configured before iOS + Android can ship. Each item maps to a specific env var, GitHub secret, or dashboard setting.

**Companion docs** (read first if you haven't):
- `LAUNCH_RUNBOOK.md` — narrative walkthrough, App Store copy, Coolify deploy
- `DEPLOYMENT.md` — signing, the full GitHub secrets table, workflows, rollback, rotation
- [android/PLAY_CONSOLE.md](android/PLAY_CONSOLE.md): Google Play, from the empty account to production

This list is sorted by topic. LAUNCH_RUNBOOK.md §1.2 has the order to work in, with the
steps that wait days or weeks first.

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
| `SUPABASE_URL` | GitHub secret, `BuildSecrets.swift`, `android/local.properties` | The Kong hostname, `https://api.lociate.app` | iOS, Android |
| `SUPABASE_ANON_KEY` | same, plus `ANON_KEY` in Coolify | JWT signed with `JWT_SECRET`, role `anon` | iOS, Android |
| `SERVICE_ROLE_KEY` | Coolify only, **never** in a client | JWT signed with `JWT_SECRET`, role `service_role` | Edge functions |
| `JWT_SECRET` | Coolify only | `openssl rand -hex 64` | Every Supabase service |
| `CERT_PIN_HASH` | GitHub secret, `BuildSecrets.swift`, `android/local.properties` | An intermediate CA key, see `DEPLOYMENT.md` §5 | iOS, Android |
| `CERT_BACKUP_PIN_HASH` | same | ISRG Root X1, see `DEPLOYMENT.md` §5 | iOS, Android |

- [ ] **⚠️** All values above generated and stored in a password manager / secrets vault
- [ ] Client values written into GitHub Actions secrets (§7)

---

## 2. iOS — Apple ecosystem (**ℹ️ Manual**, see LAUNCH_RUNBOOK.md §2)

- [ ] **⚠️** Apple Developer Program membership active ($99/yr)
- [ ] **⚠️** App ID `app.lociate.ios` registered with capabilities: Sign In With Apple, Push, App Groups, Associated Domains
- [ ] **⚠️** App ID `app.lociate.ios.widget` registered with App Groups, and `group.app.lociate.ios` assigned to both
- [ ] Sign in with Apple key (`.p8`) created, for the backend's `APPLE_SECRET` (LAUNCH_RUNBOOK.md §2.6, §7). No Services ID is needed
- [ ] **⚠️** APNs Auth Key (`.p8`) generated and downloaded (used for push via edge fns)
- [ ] **⚠️** Signing is automatic (`DEPLOYMENT.md` §2). The shared team secrets `IOS_TEAM_ID`, `IOS_ASC_KEY_ID`, `IOS_ASC_ISSUER_ID`, `IOS_ASC_KEY_BASE64` (the `.p8`, **base64-encoded**), `IOS_DEV_CERT_BASE64` and `IOS_DEV_CERT_PASSWORD` are in the repository already; check that the API key has the access `DEPLOYMENT.md` §2.2 asks for, and that the development certificate has not expired
- [ ] App record created in App Store Connect with Bundle ID `app.lociate.ios`
- [ ] **⚠️** Paid Apps Agreement active in App Store Connect, with bank account and tax forms. Without it no build gets any product and the paywall is empty (LAUNCH_RUNBOOK.md §4.0)
- [ ] Six products created with the IDs the app asks for: `premium_monthly`, `premium_yearly`, `family_monthly`, `family_yearly`, `lifetime_individual`, `lifetime_family` (LAUNCH_RUNBOOK.md §4)
- [ ] **⚠️** Version `1.0.0` created, and all six products selected on it under In-App Purchases and Subscriptions, **before** the release workflow runs. It submits for review at once (LAUNCH_RUNBOOK.md §11)
- [ ] 🔶 TestFlight internal testing group configured
- [ ] App privacy questionnaire answered (see LAUNCH_RUNBOOK.md Appendix C)

---

## 2b. Store listing assets (**ℹ️ Manual**, US-204)

Text metadata is committed and length-validated by
`scripts/check-store-metadata.py` (run it before every submission). The App Store
screenshots come from a UI test, `LociateUITests/StoreScreenshotTests`, which
`scripts/export-screenshots.sh` runs on a Mac (not in CI).

### Blocking before submission

- [ ] **⚠️** The App Review phone number stored as the `APP_REVIEW_PHONE` GitHub secret
      (with the country code), and the demo password as `APP_REVIEW_DEMO_PASSWORD`. The
      release workflow stops at its first step without either. Neither goes in
      `metadata/`, because the repository is public
- [ ] **⚠️** Demo account created and seeded with several loci **and one household**,
      so Family sharing is reviewable without the reviewer creating a second account
- [ ] **⚠️** App Store screenshots: 6.9" iPhone at exactly 1320×2868 and 13" iPad at
      exactly 2064×2752, portrait, 3–10 each. The app runs on iPad, so both are required.
      Six of each are committed in `Lociate/fastlane/screenshots/en-US`; regenerate them
      after a UI change and upload them (below)
- [ ] **⚠️** Play Store: feature graphic 1024×500, phone screenshots 2–8
      (min 320px on the short edge), 512×512 icon — generated at
      `Lociate/fastlane/store-assets/play-store-icon-512.png`

### Screenshot capture procedure

`StoreScreenshotTests` launches the Debug build on its sample screens
(`Lociate/Utilities/DemoMode.swift`): sample notes pinned around a fixed place, onboarding
skipped, the Family plan without RevenueCat, and example prices on the paywall. It skips
itself unless `TEST_RUNNER_LOCIATE_SCREENSHOTS=1`, so the CI test run only does the smoke
test. The script sets the status bar to 9:41 and the simulator's location, and fails
unless every image is the size above.

```bash
# Once: the two simulators, and BuildSecrets.swift (.github/scripts/ios-ci-secrets.sh)
xcrun simctl create "LO iPhone 6.9" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max
xcrun simctl create "LO iPad 13" com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB

scripts/export-screenshots.sh            # both; or: iphone, ipad
```

They land in `Lociate/fastlane/screenshots/en-US` as `<device>-<nn>-<screen>.png`, in
store order: map, note detail, recording (dark), list, household, paywall. That is where
`deliver` looks, and it tells the devices apart by size. The release lane keeps
`skip_screenshots: true`, so a release never replaces the listing's screenshots by
accident. Upload them on purpose, once per change, with the App Store Connect API key the
release uses (the `IOS_ASC_*` secrets) saved as a key file:

```bash
cd Lociate && bundle exec fastlane deliver --api_key_path <key.json> --app_version <version> \
  --skip_binary_upload --skip_metadata --overwrite_screenshots --force
```

- [ ] Screenshots contain no real personal data — the sample screens have only made-up notes
- [ ] Status bar shows a clean time and full battery (`xcrun simctl status_bar`)
- [ ] A proximity alert is the feature the description leads with, and no screenshot
      shows one yet: a notification can't be taken from the app's sample screens. Add one
      by hand (`xcrun simctl push`) if the listing needs it

### Data safety / privacy answers

- [ ] Play Data safety form answered for the Android app. Apple and Google both compare
      declarations against observed behaviour. The App Store answers are in
      LAUNCH_RUNBOOK.md Appendix C and must match `Lociate/PrivacyInfo.xcprivacy`:

      | Play data type | Collected | Optional for the user | Purpose |
      |---|---|---|---|
      | Location: precise and approximate | yes | yes, only notes that sync | App functionality |
      | Audio: voice or sound recordings | yes | yes, only notes that sync | App functionality |
      | App activity: other user-generated content (transcripts, categories, place names) | yes | yes, only notes that sync | App functionality |
      | Personal info: email address | yes | yes, no account needed | Account management, app functionality |
      | Personal info: name | yes | yes | Account management, app functionality |
      | Personal info: user IDs | yes | yes | Account management, app functionality |
      | Financial info: purchase history | yes | yes | App functionality |
      | Device or other IDs (the Firebase push token) | yes | yes | App functionality |
      | App info and performance: crash logs, diagnostics | yes, if `SENTRY_DSN` is set | no | Analytics |
      | App activity: app interactions; contacts, photos, messages, web history | **no** | | |

      "Shared" is **no** throughout: Contabo, RevenueCat, Google, Sentry and the mail
      provider work for us, and Play doesn't count service providers. "Processed
      ephemerally" is no. Play counts data as collected when it leaves the phone, so the
      answers stay "yes" although a phone without an account sends none of its notes
- [ ] Data deletion URL provided (Play requires one): `https://lociate.app/support/#delete-account`
- [ ] "Data is encrypted in transit" — yes; "users can request deletion" — yes
      (Settings → Delete Account, backed by `/functions/v1/api/account/delete`)

## 3. Android — Google ecosystem (**ℹ️ Manual**)

The section numbers below are those of [android/PLAY_CONSOLE.md](android/PLAY_CONSOLE.md).
Start the account, the declarations and the closed test early; Google's part takes weeks.

- [ ] **⚠️** Google Play Developer account created ($25 one-time) and verified, with a payments profile (section 1)
- [ ] **⚠️** App created in Play Console with package name `app.lociate.android`
- [ ] **⚠️** Upload keystore generated locally:
      see `DEPLOYMENT.md` §3.1, which also stores it as four GitHub secrets
- [ ] **⚠️** Google Play service account JSON created (for API uploads from CI, release rights only) → GH secret `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`
- [ ] **⚠️** A **second** service account for RevenueCat, with the rights to view and manage orders. RevenueCat shows **Valid credentials**, which can take 36 hours. Without it Google refunds every purchase after three days (section 5)
- [ ] **⚠️** Google developer notifications connected in RevenueCat and Play Console, and a test notification received (section 5)
- [ ] **⚠️** Google Maps SDK for Android API key created in Google Cloud Console, restricted to package name + SHA-1 fingerprint → GH secret `MAPS_API_KEY`
- [ ] **⚠️** Google Play Billing products configured with the same six IDs as on iOS, and imported into RevenueCat. Each of the four subscriptions has one active base plan and an active `free-trial` offer of 7 days (section 4)
- [ ] **⚠️** Background location declaration approved, with its video. No release goes out before that (section 3.1)
- [ ] **⚠️** Foreground service declaration for the microphone, with its video (section 3.2)
- [ ] **⚠️** App access: the demo account entered for the reviewer, with the Family plan (section 3.4)
- [ ] **⚠️** Content rating, target audience (13 and over), ads, account deletion and the other App content forms answered (section 3.3). Data safety is in §2b
- [ ] **⚠️** Closed test with at least 12 testers for 14 days in a row, and production access granted. Required for a personal account created after 13 November 2023 (section 7)
- [ ] **⚠️** Firebase project created and the Android app registered with package
      `app.lociate.android` (US-197). Put `google-services.json` in `android/app/`,
      the only place Gradle looks (gitignored), and in the `GOOGLE_SERVICES_JSON`
      GitHub secret. A local build without it works, with remote push off; the Play
      release workflow refuses to run without it.
- [ ] **⚠️** Firebase service-account key generated (Project settings → Service
      accounts) and set in Coolify as `FCM_SERVICE_ACCOUNT_JSON` —
      the edge functions need it to send via FCM HTTP v1
- [ ] App signing by Google Play enabled (Play App Signing)
- [ ] 🔶 Internal testing track populated with tester emails

---

## 4. Known gaps / hardening items

Open items from the 2026-07 production-readiness audit. Each maps to a
story in `prd.json` (US-185 onward) with the full finding in its `notes`.

This section is generated — run `python3 scripts/sync-launch-checklist.py` after
changing a story's status.

### Resolved (159)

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
- [x] **US-231** — Restrict which profile columns a signed-in user may write
- [x] **US-232** — Restrict database functions to the roles that need them
- [x] **US-233** — Tighten household membership and audio storage policies
- [x] **US-234** — Leaving or being removed from a household doesn't end sharing
- [x] **US-235** — Household creation is rejected by RLS on iOS
- [x] **US-236** — Server returns geography as WKB hex, which clients parse to 0,0
- [x] **US-237** — Deletions don't propagate, and updated_at is trusted from client clocks
- [x] **US-238** — Free-tier trigger blocks edits at the cap and is bypassed by un-archiving
- [x] **US-239** — Profile creation leaks email addresses to household members
- [x] **US-240** — Request signing breaks account deletion in production for every client, and the shared key ships inside the apps
- [x] **US-241** — RevenueCat subscription state never reaches the server
- [x] **US-242** — Require internal authentication on scheduled-job endpoints
- [x] **US-243** — Nightly AI summary clusters notes across a continent, duplicates itself every night, and sends transcriptions to Anthropic without disclosure
- [x] **US-244** — Account deletion can strand the auth user permanently and doesn't clean every store
- [x] **US-245** — Push is unconfigurable in production and the promised household-share push doesn't exist
- [x] **US-246** — Sidecar operational gaps: no graceful shutdown, one-way Redis failover, raw IPs and unredacted error objects in logs
- [x] **US-247** — No API contract, dead endpoints, and backend tests that hide real privileges
- [x] **US-248** — Backend compose stack cannot boot or authenticate: Kong keys are literal placeholders, a healthcheck can never pass, and the DB image has no Supabase roles or schemas
- [x] **US-249** — Brute-force protection is decorative, and production auth has no email delivery or verification
- [x] **US-250** — No backup, restore, or rollback path for the only copy of users' recordings
- [x] **US-251** — Production compose drops push, crash-reporting and log settings, and the runbook deploys the dev compose file
- [x] **US-252** — Home page publishes testimonials and a 5-star aggregateRating for an app that has no App Store listing
- [x] **US-254** — Every download and review link is dead, and the smart banner still says APPSTORE_ID
- [x] **US-255** — Support contact form posts to an endpoint that does not exist
- [x] **US-256** — Fallback pages for /open/<id> and /locus/<id> return 404, and the /open script builds an invalid app URL
- [x] **US-257** — Site sends no security headers and no caching policy for hashed assets
- [x] **US-258** — Missing OG image, touch icon and 404 page; sitemap lists a noindex page; invalid structured data
- [x] **US-259** — Marketing site is the generic SaaS template the craft floor rejects and never shows the product
- [x] **US-260** — Site, FAQ and store copy promise behaviour the product does not have
- [x] **US-261** — Public repo runs pull_request jobs on a persistent self-hosted Mac, so a fork PR can execute code on it
- [x] **US-262** — iOS CI and release pipelines cannot run: retired macos-14 image, missing Xcode 15.4, and a secrets script that breaks on macOS
- [x] **US-263** — No signed release can be produced on either platform: Android has no signingConfig, iOS match skips the widget and signing is Automatic with an empty team
- [x] **US-264** — Crash reporting, request signing and FCM are never passed into release builds
- [x] **US-265** — Workflow inputs are interpolated straight into shell scripts that hold signing secrets
- [x] **US-266** — Versioning is unreliable: three iOS workflows use independent run numbers, agvtool has no versioning system, and one click auto-releases to the public
- [x] **US-267** — No web deployment pipeline, no Pages config, and CI would publish placeholder association files
- [x] **US-268** — No vulnerability reporting policy, dependency updates, code scanning, code owners or token restrictions
- [x] **US-269** — Android lint gate is fake: ktlint isn't installed and its failure is swallowed; instrumented tests never run
- [x] **US-270** — End-of-life runtime and vulnerable dependencies: Node 20 everywhere, Astro 4, and iOS packages never locked
- [x] **US-271** — Operator docs give wrong triggers, wrong secret names and a wrong API-key format
- [x] **US-272** — Recording runs off the main thread, so its timers never fire and SwiftData's main context is mutated from a background thread
- [x] **US-273** — Users who sign in still appear signed out, sessions are not restored, and Settings Sign Out does not sign out
- [x] **US-274** — Certificate pinning rejects every connection for non RSA-2048 keys, and the default backup pin can never match
- [x] **US-275** — Finishing onboarding leaves a blank screen, because UserDefaults-backed properties are not observed
- [x] **US-276** — Clear Cache can delete every recording if its database read fails, and a store that fails to open crashes every launch
- [x] **US-277** — Session and audio keys cannot be read while the phone is locked, so background work will fail
- [x] **US-278** — The security log is always empty, and analytics counts security events as app launches while sending email hashes
- [x] **US-279** — Deleting a note from the detail screen destroys its audio but keeps the note; edits are never saved
- [x] **US-280** — Proximity alerts never fire: GeofenceManager's loci provider and entry handler are never set
- [x] **US-281** — Alerts are off by default, the shown quiet hours are not applied, and the Archive action does nothing
- [x] **US-282** — Onboarding never requests Always location, which background geofences need, and its privacy copy is wrong
- [x] **US-283** — Notes are pinned to a stale location, or to 0,0 when there is no fix
- [x] **US-284** — In-place audio encryption can lose recordings, breaks fallback transcription and fails silently
- [x] **US-286** — Downloaded loci land at 0,0, and remote edits never apply
- [x] **US-287** — Edits and deletes never sync, deleted notes come back, and local edits can be overwritten
- [x] **US-288** — Recordings never reach the server, and downloaded audio could not be played
- [x] **US-289** — Cloud sync never runs on iOS and has no Premium gate
- [x] **US-290** — Household create, join and invite all fail against the real backend
- [x] **US-291** — Sharing an existing note from Edit or the context menu shares it with nobody, and shared notes lose their author
- [x] **US-292** — Both account-deletion paths fail, and one tells the user it worked
- [x] **US-293** — Purchases are not tied to the account, and paying users can be blocked at 10 notes
- [x] **US-294** — Tier limits are not enforced or explained: hitting the cap does nothing, and AI and search are free
- [x] **US-295** — The paywall lacks auto-renew disclosure and states prices, discounts and trials it cannot back up
- [x] **US-296** — Turning on Face ID lock has no usage description, and Export hands the user unplayable files
- [x] **US-297** — Password reset and email confirmation links go nowhere, and email sign-ups expose their address to family
- [x] **US-299** — Archived notes cannot be found or restored, and the notification Archive action does nothing
- [x] **US-300** — List contents go stale after create and delete, and search covers only loaded pages
- [x] **US-301** — Deep links push twice, ignore the current tab and reopen after Back
- [x] **US-302** — The visual design is the stock blue and indigo template, with two token systems and three chip components
- [x] **US-303** — Icon-only controls lack VoiceOver labels and several targets are under 44pt
- [x] **US-304** — Screens clip at large text sizes, and category colours fail contrast
- [x] **US-305** — Widget data goes stale, has no localized strings or colours, and exposes a non-working shortcut
- [x] **US-306** — Finished-looking screens are never shown, and Settings has duplicate or silent actions
- [x] **US-307** — Count strings have no plural forms and some text bypasses localization
- [x] **US-309** — Android module does not compile: static SupabaseClientProvider use, wrong auth API, unqualified Context in Hilt graph
- [x] **US-310** — local.properties is never read, and a release-only Maps key check runs at configuration time for every build
- [x] **US-311** — Hilt workers cannot be instantiated: no HiltWorkerFactory, so sync and geofence registration never run
- [x] **US-312** — Authentication is a dead end: sign-in never calls AuthRepository; no sign-up, reset, sign-out or session restore
- [x] **US-313** — Session tokens are stored in plain SharedPreferences while the secure token keys are never written
- [x] **US-314** — No runtime permission is ever requested, and tapping Record without the mic permission crashes
- [x] **US-315** — Onboarding is unreachable and does not cover permissions or a first note
- [x] **US-316** — Room schemas are not committed, so the migration test cannot run and future migrations are unprotected
- [x] **US-317** — Saving can silently do nothing or pin the note to a stale place
- [x] **US-318** — Recording is not protected: no foreground service, and back navigation leaves the microphone running
- [x] **US-319** — Speech recognition is effectively unavailable on Android 11+, may be cloud-based, and drops text
- [x] **US-320** — Geofences notify at the wrong time and are never removed or rotated
- [x] **US-321** — Post-recording sheet hides the transcript, playback, location and suggested category, and has no Share with family toggle
- [x] **US-322** — Notification taps, App Links and widget taps are ignored by MainActivity
- [x] **US-323** — Biometric lock discards navigation and in-progress work each time the app is backgrounded
- [x] **US-324** — Sync payload does not match public.loci: every Android upload and download fails
- [x] **US-325** — Sync is upload-only and loses changes: no download, edits not flagged, deletes resurrect, no audio download
- [x] **US-326** — Household create and join cannot succeed against the schema or RLS, and edge invite routes are unused
- [x] **US-327** — Household members screen shows Remove to every member, never offers Leave, and Leave can be cancelled by its own navigation
- [x] **US-328** — Purchases unlock nothing: tier is never persisted, never sent to the server, and tier gates have no callers
- [x] **US-329** — Dependency and SDK levels are likely below Google Play's current submission minimums
- [x] **US-330** — No in-app account deletion or data export, and edge request signing would fail behind Kong
- [x] **US-331** — Queued FCM tokens are not flushed when a session or network returns
- [x] **US-332** — Certificate pins apply to *.supabase.co, but production is api.lociate.app, so pinning never takes effect
- [x] **US-333** — Swipe-to-archive never archives and Undo does nothing
- [x] **US-334** — Detail screen: Edit is dead, delete is instant and leaves audio behind, resume restarts the clip, and a missing note shows a blank page
- [x] **US-335** — Settings is mostly decorative: hard-coded Guest/Free account, a no-op Proximity Alerts toggle, and dead Data Management and About rows
- [x] **US-336** — Map has no current-location dot, recentre button, clustering, map style or attribution, opens on the wrong place, and its search button overlaps the filter chips
- [x] **US-337** — Search shows nothing for no results or short queries, and the list lacks sorting, sections, bulk actions and manual sync
- [x] **US-338** — Widget is always locked or stale
- [x] **US-339** — About 130 user-facing strings are hard-coded in Compose and services; most of strings.xml is unused
- [x] **US-340** — TalkBack cannot name the record button; settings switches are unlabeled, and brand colours fail WCAG contrast
- [x] **US-341** — System-bar insets are applied twice, the keyboard covers form fields, and dark mode starts on a white window
- [x] **US-342** — No Android test covers a screen, ViewModel or navigation route, which is how dead buttons passed as done
- [x] **US-343** — Release pipeline signs with the existing App Store Connect key and runs CI on develop
- [x] **US-344** — App fixes for App Store quality
- [x] **US-345** — Backend hardening
- [x] **US-346** — UI test target and App Store screenshots
- [x] **US-347** — Idempotent migrations with a ledger and migrate-push

### Still open (5) — resolve or explicitly defer before launch

- [ ] **US-253** — Privacy policy omits Anthropic, Sentry, push and speech services, and makes statements the code contradicts
- [ ] **US-285** — Recordings are not protected from interruptions, and last words and long notes are lost
- [ ] **US-298** — Biometric lock and app-switcher cover do not cover sheets
- [ ] **US-308** — There are no tests for sync, sharing, auth or recording, and nothing checks the client-server contract
- [ ] **US-348** — Polish what the screenshots showed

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
- [ ] **⚠️** The `migrate` container exited with 0 and its log ends in `Applied` or `Up to date`. It runs `scripts/apply-migrations.sh` on every deploy (LAUNCH_RUNBOOK.md §8.4)
- [ ] **⚠️** `010_fix_rls_recursion.sql` applied — without it every authenticated read of `loci` fails with "infinite recursion detected in policy" (US-218)
- [ ] **⚠️** Audio storage bucket `loci-audio` exists and is private
- [ ] **⚠️** Email works: `SMTP_*` set, SPF and DKIM records in DNS, and a confirmation and a password reset both received at an address outside your own domain
- [ ] **⚠️** Backups on: `BACKUP_*` set (LAUNCH_RUNBOOK.md §8.7), the `backup` container healthy, a file in the bucket, the private key in the password manager and **not** on the server
- [ ] **⚠️** One backup proven with `restore.sh --check`, and a quarterly reminder to do it again
- [ ] **⚠️** A copy of every Coolify variable in the password manager; the backups do not contain them
- [ ] **⚠️** Edge functions sidecar deployed from `backend/docker-compose.prod.yml`, with every variable in LAUNCH_RUNBOOK.md §8.3 set in Coolify
- [ ] 🔶 Push credentials set: `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_TOPIC` (US-196) and `FCM_SERVICE_ACCOUNT_JSON` (US-197). Without them the digest and household-share pushes deliver nothing
- [ ] **⚠️** TLS cert issued (Let's Encrypt via Coolify) — needed before extracting pins (`DEPLOYMENT.md` §5)
- [ ] 🔶 Redis container healthy (keeps the sidecar's rate limits across restarts)
- [ ] RevenueCat webhook endpoint registered in RevenueCat dashboard → `https://edge.lociate.app/api/webhook/revenuecat`, with an `Authorization` header equal to `REVENUECAT_WEBHOOK_SECRET`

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
      `docker compose -f backend/docker-compose.prod.yml ps` shows edge-functions as
      `healthy`
- [ ] Confirm cron outcomes appear in logs — `{"msg":"cron completed","job":"..."}`
      for the hourly digest, the daily login-attempt cleanup and the daily purge of
      deleted notes

> The compose healthcheck previously ran `curl -f http://localhost:3000/health`,
> which failed on two counts: the image ships no curl, and the route is
> `/api/health`. The container was permanently unhealthy, so with `restart: always`
> it restart-looped and Traefik never routed to it. Now `node healthcheck.mjs`,
> declared in both the Dockerfile and compose.

## 6. Third-party dashboards (**ℹ️ Manual**)

- [ ] **RevenueCat** — project created, Apple + Google entitlements configured, and a current offering whose six package identifiers equal the product IDs; the public **Apple** key copied into `REVENUECAT_API_KEY` and the public **Google** key into `REVENUECAT_ANDROID_API_KEY`. (LAUNCH_RUNBOOK.md §5)
- [ ] **TelemetryDeck** — app created; App ID → GH secret `TELEMETRYDECK_APP_ID`. (LAUNCH_RUNBOOK.md §6)
- [ ] **Sentry** (US-199) — project created for each surface; DSNs into
      `SENTRY_DSN` (GitHub secret for iOS/Android builds, Coolify for edge).
      An empty DSN disables reporting cleanly, so this is feature-gated, not a
      blocker — but shipping without it means a launch-day crash loop is invisible
      until store reviews arrive.
- [ ] **Cloudflare Pages** — project connected to this repository with root directory `web` and `develop` as the production branch (§9a, `DEPLOYMENT.md` §8)

---

## 7. GitHub Actions secrets

`DEPLOYMENT.md` §6 is the full table, with the format of each value. CI fails if this list
and the workflows disagree.

Both iOS workflows check their required secrets in their first step and name every one
that is missing.

**iOS (testflight.yml, release.yml)**
- [x] `IOS_TEAM_ID`
- [x] `IOS_ASC_KEY_ID`, `IOS_ASC_ISSUER_ID`, `IOS_ASC_KEY_BASE64` (base64)
- [x] `IOS_DEV_CERT_BASE64`, `IOS_DEV_CERT_PASSWORD`
- [ ] `SUPABASE_URL`, `SUPABASE_ANON_KEY`
- [ ] `REVENUECAT_API_KEY`
- [ ] `TELEMETRYDECK_APP_ID`
- [ ] `CERT_PIN_HASH`, `CERT_BACKUP_PIN_HASH`
- [ ] 🔶 `SENTRY_DSN` (empty means no crash reports)
- [ ] 🔶 `SLACK_WEBHOOK_URL`

**iOS, App Store only (release.yml)**
- [ ] `APP_REVIEW_DEMO_PASSWORD`
- [ ] `APP_REVIEW_PHONE`

**Android (android-release.yml)**
- [ ] `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`
- [ ] `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`
- [ ] `GOOGLE_SERVICES_JSON` (base64; decoded to `android/app/google-services.json`)
- [ ] `REVENUECAT_ANDROID_API_KEY`
- [ ] `MAPS_API_KEY`
- [ ] `SUPABASE_URL`, `SUPABASE_ANON_KEY`
- [ ] `CERT_PIN_HASH`, `CERT_BACKUP_PIN_HASH`
- [ ] 🔶 `SENTRY_DSN`

**Repository variable**
- [ ] 🔶 `RUNNER_MACOS` set to the label of the self-hosted Mac. While it is unset `master`
      uses GitHub's hosted Mac, like develop, the other branches and pull requests

Server secrets are not GitHub secrets. They live in Coolify, listed in
`LAUNCH_RUNBOOK.md` §8.3.

---

## 7b. Branch protection and required checks (manual)

Until this is configured, CI runs but nothing enforces it. Repo → Settings →
Branches → add a rule for `master`:

- [ ] Require a pull request before merging, with review from Code Owners
- [ ] Require status checks to pass, with these selected:
  - [ ] `Workflow Policy`: runner routing, action pins, secrets, doc links
  - [ ] `Xcode Project Up To Date`: fails if `project.pbxproj` drifts from the source
        tree (this drift is what made the app uncompilable; see US-185)
  - [ ] `Fastlane Config`
  - [ ] `Edge Functions - Typecheck & Test`
  - [ ] `Backend - Migrations & RLS Isolation`: the cross-tenant isolation proof, and a
        backup and restore of the seeded database
  - [ ] `Backend - Production Stack`: boots `docker-compose.prod.yml` and uses it
  - [ ] `Build Marketing Site`
  - [ ] `Secret Scan`
  - [ ] `Lint & Static Analysis`, `Build & Test`, `Minified Release Bundle`,
        `Instrumented Smoke Tests` (Android)
  - [ ] `SwiftLint`, `Build (iOS Simulator)`, `Unit Tests`,
        `Interface checks and logic tests (Linux)` (iOS)
- [ ] Require branches to be up to date before merging
- [ ] Do not allow bypassing the above settings
- [ ] Every other setting under "Repository settings" in [SECURITY.md](SECURITY.md#repository-settings-the-pipeline-depends-on),
      above all the approval rule for fork pull requests, because this repository is
      public and has a self-hosted runner

## 8. Local dev quickstart (for new contributors)

```bash
# iOS
cp Lociate/Configuration/BuildSecrets.swift.example Lociate/Configuration/BuildSecrets.swift
# then edit BuildSecrets.swift with local Supabase URL + anon key

# Android
cp android/local.properties.example android/local.properties
# then edit local.properties with SUPABASE_URL, SUPABASE_ANON_KEY, MAPS_API_KEY

# Backend
scripts/generate-backend-env.sh --local > backend/.env
# docker-compose.yml is for local use only:
docker compose -f backend/docker-compose.yml up -d --build
```

To regenerate secret files from env vars (mirrors what CI does):

```bash
export SUPABASE_URL=... SUPABASE_ANON_KEY=... REVENUECAT_API_KEY=... \
       TELEMETRYDECK_APP_ID=... CERT_PIN_HASH=... MAPS_API_KEY=... \
       REVENUECAT_ANDROID_API_KEY=...
bash scripts/generate-secrets.sh --all
```

---

## 9. Certificate pin hashes

- [ ] **⚠️** `CERT_PIN_HASH` is an intermediate CA key and `CERT_BACKUP_PIN_HASH` the ISRG
      Root X1 key, extracted from the production host as `DEPLOYMENT.md` §5 describes. A
      pinned leaf locks out every installed app at the next certificate renewal.

---

## 9a. Website on Cloudflare Pages (OWNER)

Everything here happens once, by the owner, in Cloudflare and in two files. Work lands on
`develop`, so that is the branch Pages publishes.

- [ ] **⚠️** Connect the project. Cloudflare > Workers & Pages > Create > Pages > Connect to
      Git > `dj-pearson/Loci`. Project name `lociate-web` (as in `web/wrangler.toml`),
      **production branch `develop`**, root directory `web`, framework preset none, build
      command `npm run build`, output directory `dist`. Leave preview deployments on for
      the other branches
- [ ] **⚠️** Set the build values in `web/wrangler.toml` under `[vars]`, commit and push to
      develop. `APPLE_TEAM_ID` is the 10-character Team ID from
      [Membership details](https://developer.apple.com/account#MembershipDetailsCard), the
      same value as the `IOS_TEAM_ID` GitHub secret. `ANDROID_SHA256_CERT_FP` is in §9b
      and can wait until the Android app is in Play Console. Both are public. While
      `APPLE_TEAM_ID` is empty the Pages build stops with `APPLE_TEAM_ID is not set`. Cloudflare documents build-time
      access only for variables set under Settings > Variables and Secrets; if that error
      appears while `web/wrangler.toml` has the value, move all of `[vars]` there and
      delete the section from the file
- [ ] **⚠️** Fill in every fact in `web/src/legal.ts`: the legal entity, its postal address,
      the governing state, the country of the Contabo server, and the email provider that
      sends confirmation and reset mail. A Pages build stops while one is empty, and the
      privacy policy and terms print them. Update the `updated` date on both pages
- [ ] **⚠️** Attach the domains. The Pages project > Custom domains > add `lociate.app`, then
      `www.lociate.app`. Both apps claim links on both, so don't redirect one to the other
- [ ] **⚠️** Check the AASA file on both hosts once the first deploy is live. It must answer
      200 without a redirect, as `application/json`, and name the real team:
      ```
      for host in lociate.app www.lociate.app; do
        curl -sI "https://$host/.well-known/apple-app-site-association" | grep -iE '^HTTP|content-type'
        curl -s "https://$host/.well-known/apple-app-site-association" | grep '\.app\.lociate\.ios"'
      done
      ```
      The second line must show `"<your team id>.app.lociate.ios"`, not `DEVTEAMID0`. Then
      the rest of §9b

## 9b. Deep links — verification (**ℹ️ Manual**, US-203)

The AASA file previously contained the literal placeholder `TEAM_ID`, and no
`assetlinks.json` existed at all, so universal links were broken on iOS and absent
on Android. Both files are now generated at build time by
`web/scripts/generate-association-files.mjs`.

- [ ] **⚠️** `APPLE_TEAM_ID` filled in under `[vars]` in `web/wrangler.toml`. While the
      file is there Pages takes no variables from the dashboard (the build fails
      without it in production, by design)
- [ ] **⚠️** Before Android ships: `ANDROID_SHA256_CERT_FP` in the same place, set to every **Play App Signing** SHA-256
      fingerprint that Play lists, with commas between them. Not the local upload keystore,
      since Play re-signs the bundle (`android/PLAY_CONSOLE.md`, section 2). Until then
      `assetlinks.json` is an empty list. The build stops if this is empty once
      `PUBLIC_PLAY_STORE_URL` is set
- [ ] Verify both files are served as `application/json` with no redirect:
      ```
      curl -sI https://lociate.app/.well-known/apple-app-site-association | grep -i content-type
      curl -sI https://lociate.app/.well-known/assetlinks.json | grep -i content-type
      ```
      Repeat for `www.lociate.app`, which both apps claim too (`DEPLOYMENT.md` §8).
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

## 9c. After the stores approve

- [ ] `PUBLIC_APP_STORE_ID` and `PUBLIC_PLAY_STORE_URL` filled in under `[vars]` in
      `web/wrangler.toml` and pushed. Until then every page says that Lociate isn't in
      either store. Then check the store buttons, the banner in Safari on an iPhone and an
      `/open/` page (LAUNCH_RUNBOOK.md §11)

## 10. Go/no-go gate

Before flipping the App Store / Play Store listings to **Ready for Review**:

1. Every box in §1, §2, §3, §5, §6, §7, §7b, §9a, §9b is ticked.
2. **CI is green on `master`** — not merely configured. Branch protection (§7b) must
   list the checks as required; until then CI runs but nothing enforces it. Prior to
   US-193 no workflow had ever executed against this repository, so a green badge is
   only meaningful after the trigger fix.
3. Every item in §4 is resolved or explicitly deferred with a tracked issue, and the
   deferral is recorded in `prd.json`.
4. `scripts/apply-migrations.sh --status` on the production database lists every
   file in `backend/migrations/` as applied.
5. A real device has been verified end to end on both platforms: record → save →
   leave → return → proximity notification → open from the notification.
6. The rollback steps in `DEPLOYMENT.md` §9 have been read by whoever is on call, and a
   Coolify redeploy of an older commit has been tried once.
7. A backup of the production server from the last 7 days passed `restore.sh --check`.
