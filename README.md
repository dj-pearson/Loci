# Lociate — Your Spatial Memory

Voice-first app for iOS and Android that pins voice notes to GPS coordinates. When you return to a location, your notes find you through a notification raised on the phone. Family members share notes through invite-only household groups.

**Built by Pearson Media LLC** | [lociate.app](https://lociate.app)

---

## Tech Stack

| Layer | Technology |
|-------|-----------|
| iOS App | Swift 5.9+, SwiftUI, SwiftData, CoreLocation (CLMonitor), Apple Speech, MapKit, WidgetKit |
| Android App | Kotlin, Jetpack Compose, Room, Google Maps, geofencing, Glance |
| Auth | Supabase Auth (Apple Sign In + Email) |
| Backend | Self-hosted Supabase, PostgreSQL 15+ with PostGIS, on Contabo/Coolify |
| Edge Functions | Node.js 24 + Hono framework (Docker sidecar) |
| Subscriptions | RevenueCat |
| Analytics | TelemetryDeck (iOS only) |
| Crash reports | Sentry, when a DSN is set |
| Marketing Site | Astro + Tailwind on Cloudflare Pages |
| CI/CD | GitHub Actions, Fastlane, SwiftLint, ktlint |

## Project Structure

```
Loci/
├── CLAUDE.md                 # Project context for Claude Code
├── prd.json                  # Ralph user stories
├── progress.txt              # Ralph progress tracker
├── ralph-prompt.md           # Prompt fed to each Ralph iteration
├── ralph.ps1                 # Ralph loop script (PowerShell/Windows)
├── ralph.sh                  # Ralph loop script (Bash/macOS/Linux)
├── Lociate/                  # Xcode project
│   ├── Models/               # SwiftData @Model classes
│   ├── ViewModels/           # @Observable view models
│   ├── Views/                # SwiftUI views (MapView, Record, Detail, etc.)
│   ├── Services/             # Business logic (Location, Audio, Sync, etc.)
│   ├── Widget/               # WidgetKit extension
│   ├── Utilities/            # Helpers, extensions, constants
│   ├── LociateTests/         # Unit tests
│   └── fastlane/             # Lanes and the App Store listing
├── android/                  # Android app
├── backend/
│   ├── init/                 # Roles and schemas for a new database
│   ├── migrations/           # PostgreSQL schema migrations
│   ├── docker-compose.yml    # Local development
│   └── docker-compose.prod.yml # Production, on Coolify
├── edge-functions/           # Node.js + Hono Docker sidecar
├── design/                   # Icon artwork, the source of the generated PNGs
├── docs/API_CONTRACT.md      # What the backend accepts and returns
├── scripts/                  # Generators, migrations, checks
├── web/                      # Astro marketing site
└── .github/workflows/        # CI/CD pipelines
```

Shipping, signing, secrets and rollback are in [DEPLOYMENT.md](DEPLOYMENT.md), the store and
server setup in [LAUNCH_RUNBOOK.md](LAUNCH_RUNBOOK.md), and vulnerability reports in
[SECURITY.md](SECURITY.md).

---

## Building and Verifying

### iOS

The Xcode project is **generated**, not hand-edited — it had previously drifted to
the point where 72 of 104 Swift files belonged to no target and the app could not
compile (US-185). After adding or removing a Swift file:

```bash
python3 scripts/generate-xcodeproj.py           # regenerate project.pbxproj + scheme
python3 scripts/generate-xcodeproj.py --check    # what CI enforces
```

Before the first build you need `BuildSecrets.swift`, which is gitignored:

```bash
cp Lociate/Configuration/BuildSecrets.swift.example \
   Lociate/Configuration/BuildSecrets.swift
# or generate it from environment variables, as CI does:
SUPABASE_URL=... SUPABASE_ANON_KEY=... REVENUECAT_API_KEY=... \
  TELEMETRYDECK_APP_ID=... CERT_PIN_HASH=... bash scripts/generate-secrets.sh --ios
```

SPM dependencies (supabase-swift, RevenueCat, TelemetryDeck, Sentry) resolve on the first
build, at the versions in the committed `Package.resolved`. The ranges are in
`scripts/generate-xcodeproj.py`. CI fails when the two no longer fit together.

Replace the simulator below with one from `xcrun simctl list devices available`.

```bash
xcodebuild -project Lociate/Lociate.xcodeproj -scheme Lociate \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -project Lociate/Lociate.xcodeproj -scheme Lociate \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17' test
```

App icons are generated from `design/*.svg` (requires `pip install cairosvg pillow`):

```bash
python3 scripts/generate-app-icons.py
```

### Android

```bash
cp android/local.properties.example android/local.properties   # then fill in
cd android && ./gradlew assembleDebug
./gradlew testDebugUnitTest
./gradlew ktlintCheck      # ktlintFormat fixes most findings
```

A release build fails when `SUPABASE_URL` (which has to be https), `SUPABASE_ANON_KEY` or
`MAPS_API_KEY` is missing or a placeholder, and without the upload key (`DEPLOYMENT.md`
§3.1). For a throwaway build, `-PallowMissingMapsKey` skips the Maps check and
`-PallowUnsignedRelease` the signing one.

### Edge functions

Node 24, as in CI.

```bash
cd edge-functions
npm ci
npm run typecheck
npm test
npm run build
```

### Backend

Run the whole backend locally with Docker:

```bash
scripts/generate-backend-env.sh --local > backend/.env
docker compose -f backend/docker-compose.yml up -d --build
```

Migrations run on every start, through a runner that records each file's checksum, so a
partial or double apply is detectable. Every migration is safe to run twice. To push new
migrations by hand (DEPLOYMENT.md §1.1):

```bash
DATABASE_URL=postgres://... scripts/migrate-push.sh production   # lists, asks, applies
PGHOST=... PGUSER=... PGDATABASE=... scripts/apply-migrations.sh --dry-run
PGHOST=... PGUSER=... PGDATABASE=... scripts/apply-migrations.sh --status
```

The RLS isolation suite applies every migration to a scratch database and asserts
that one household cannot reach another's data. It also backs up and restores the result.
It needs PostgreSQL with PostGIS, and `age`:

```bash
PGHOST=... PGUSER=postgres bash scripts/run-backend-tests.sh
python3 backend/tests/compose_test.py         # compose files, Kong config, runbook
python3 backend/tests/stack/stack_test.py     # boots the production stack; needs Docker
```

### Workflows and docs

```bash
python3 .github/scripts/check-workflows.py    # runner routing, action pins, permissions
python3 .github/scripts/check-docs.py         # secret names, links and section numbers
python3 scripts/check-store-metadata.py       # store listing limits, wording and file layout
python3 -m unittest discover -s .github/scripts/tests
```

### Marketing site

```bash
cd web && npm ci && npm test && npm run build && npm run check:site
npm run images             # after changing design/AppIcon.svg or the share image
```

The build generates `.well-known/apple-app-site-association` and `assetlinks.json`
from `APPLE_TEAM_ID` and `ANDROID_SHA256_CERT_FP`. In production it fails without the
team ID, and without the fingerprints once `PUBLIC_PLAY_STORE_URL` is set — the previously committed file contained a literal `TEAM_ID`
placeholder, which silently broke every universal link.

---

## Ralph Autonomous Build System

This project uses [Ralph](https://ghuntley.com/ralph/) by Snarktank for autonomous iterative development. Ralph runs Claude Code CLI in a loop, completing one user story per iteration. The `prd.json` and `progress.txt` files serve as memory between iterations.

### Prerequisites

- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code) installed and authenticated
- Python 3.x (for JSON parsing)
- Git

### Running Ralph

#### PowerShell (Windows)

```powershell
# Run all stories
.\ralph.ps1

# Run a specific number of stories
.\ralph.ps1 -MaxIterations 10

# Allow more Claude turns per story (for complex stories)
.\ralph.ps1 -MaxTurns 100

# Longer pause between iterations (seconds)
.\ralph.ps1 -Delay 30

# Stop the loop if a story fails
.\ralph.ps1 -StopOnFail

# Combine options
.\ralph.ps1 -MaxIterations 20 -MaxTurns 100 -Delay 15 -StopOnFail
```

#### Bash (macOS / Linux / Git Bash)

```bash
# Run all stories
bash ralph.sh

# Run a specific number of stories
bash ralph.sh --max-iterations 10

# Allow more Claude turns per story
bash ralph.sh --max-turns 100

# Longer pause between iterations
bash ralph.sh --delay 30

# Stop on failure
bash ralph.sh --stop-on-fail

# Show help
bash ralph.sh --help
```

### How It Works

1. Script reads `prd.json` and finds the first story where `passes: false`
2. Sends `ralph-prompt.md` to `claude -p` (non-interactive CLI mode)
3. Claude reads `CLAUDE.md` for project context, implements the story, verifies acceptance criteria
4. Claude updates `prd.json` (marks `passes: true`) and `progress.txt` (checks off the story)
5. Claude commits the work with a conventional commit message
6. Script checks if the story was completed, logs output to `.ralph-logs/`
7. Moves to the next story. Repeats until done or max iterations reached.

Each iteration is a **fresh Claude context** — `prd.json`, `progress.txt`, and git history are the memory between iterations.

### Monitoring Progress

```powershell
# Check how many stories are done
python -c "import json; d=json.load(open('prd.json','r',encoding='utf-8')); done=sum(1 for s in d['userStories'] if s['passes']); print(f'{done}/{len(d[\"userStories\"])} stories complete')"

# View iteration logs
ls .ralph-logs/

# Check git log for completed stories
git log --oneline
```

### Key Files

| File | Purpose |
|------|---------|
| `prd.json` | All user stories with acceptance criteria. Source of truth for what to build. |
| `progress.txt` | Human-readable progress tracker with phase groupings and context notes for Ralph. |
| `ralph-prompt.md` | The exact prompt sent to Claude each iteration. Instructs it to find, implement, verify, and commit one story. |
| `CLAUDE.md` | Project architecture, coding standards, and build commands. Auto-loaded by Claude Code every iteration. |
| `.claude/settings.local.json` | Pre-approved tool permissions so Claude can work autonomously (git, file ops, build). |
| `.ralph-logs/` | Per-iteration log files for debugging. |

---

## Monetization

| | Free | Premium ($3.99/mo) | Family ($5.99/mo) |
|---|------|--------------------|--------------------|
| Loci limit | 10 | Unlimited | Unlimited |
| AI categorization | — | Yes | Yes |
| Cloud sync | — | Yes | Yes |
| Widget | — | Yes | Yes |
| Search | — | Yes | Yes |
| Family sharing | — | — | Yes (up to 6) |
| Yearly | — | $29.99/yr | $44.99/yr |
| Lifetime | — | $59.99 | $89.99 |

---

## License

Proprietary, all rights reserved. See [LICENSE](LICENSE).
