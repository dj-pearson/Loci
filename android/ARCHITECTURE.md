# Lociate Android -- Architecture Document

## 1. Architecture Decision: Native Kotlin/Jetpack Compose

**Decision**: Build the Android app as a fully native Kotlin application using Jetpack Compose, rather than adopting Kotlin Multiplatform (KMP) with shared business logic.

**Rationale**:

- **Platform-specific APIs dominate the codebase.** Lociate's core functionality relies heavily on APIs that have no cross-platform abstraction: `FusedLocationProviderClient` and `GeofencingClient` for location/geofencing, `MediaRecorder` for audio capture, `SpeechRecognizer` for on-device transcription, and `WorkManager` for Doze-compatible background sync. A KMP shared module would need `expect`/`actual` declarations for nearly every service, negating the code-sharing benefit.

- **No shared UI benefit.** iOS uses SwiftUI and Android uses Jetpack Compose. These are fundamentally different UI toolkits. KMP does not share UI code between them (Compose Multiplatform for iOS is experimental and not production-ready for this use case). The UI layer -- which constitutes the majority of app code -- would remain platform-specific regardless.

- **Simpler dependency graph.** Native Android avoids the Gradle complexity of KMP modules, version alignment issues between Kotlin/Native and JVM targets, and the overhead of maintaining `commonMain`/`androidMain`/`iosMain` source sets for minimal shared code.

- **Same Supabase backend.** Both platforms consume the identical PostgREST API and Storage endpoints. The `supabase-kt` SDK provides idiomatic Kotlin access that mirrors what `supabase-swift` provides on iOS. There is no shared networking layer to extract.

- **Team velocity.** A single-platform native codebase is easier to onboard contributors to, debug, and maintain than a multiplatform project with platform bridging layers.

---

## 2. iOS to Android Service Mapping

| iOS | Android | Notes |
|-----|---------|-------|
| CoreLocation + CLMonitor | FusedLocationProviderClient + GeofencingClient | Android supports up to 100 geofences vs iOS 20. The nearest 99 notes are monitored. |
| SwiftData (`@Model`, `@Query`) | Room (`@Entity`, `@Dao`) | Flow-based reactive queries replace SwiftData's `@Query` macro. |
| Keychain Services | EncryptedSharedPreferences (AES-256-GCM) | AndroidX Security library. Holds the Supabase session through `SecureSessionManager`. If the Keystore fails, the file is recreated once; after that, values stay in memory and are never written in the clear. |
| AVFoundation (AVAudioRecorder/AVAudioPlayer) | MediaRecorder + MediaPlayer | Same M4A/AAC 64kbps mono format. Foreground service required for background recording. |
| Apple Speech (SFSpeechRecognizer) | Android SpeechRecognizer | On-device recognizer only (Android 12+), so audio never leaves the phone. Without it the user types the transcript. |
| MapKit + custom Annotations | Google Maps SDK (Compose) | `GoogleMap` composable with `Clustering` from maps-compose-utils, `CameraPositionState` for viewport. |
| WidgetKit + AppIntents | Glance (Jetpack Compose widgets) | `NearbyLociWidget`, Premium only. `WidgetRefresher` redraws it when notes, the position or the app lock change. With the lock on it shows categories and distances, no text and no place names. |
| RevenueCat SDK | Google Play Billing Library | RevenueCat optional for cross-platform receipt unification. |
| supabase-swift | supabase-kt | Same Supabase backend, same API. Ktor engine for HTTP transport. |
| Observation framework (`@Observable`) | StateFlow / SharedFlow | Kotlin coroutines and Flow replace Apple's Observation/Combine. ViewModels expose `StateFlow`. |
| Combine publishers | Kotlin Flow | `stateIn(WhileSubscribed(5000))` for lifecycle-aware collection. |
| BackgroundTasks framework | WorkManager | Doze-compatible deferred work. `CoroutineWorker` for suspend function support. `LociateApplication` supplies the Hilt worker factory, so the default WorkManager initializer is removed in the manifest. |
| APNS (Push Notifications) | FCM (Firebase Cloud Messaging) | Same Supabase triggers, different push delivery channel. |
| `@main` App struct | `@HiltAndroidApp` Application | Hilt for dependency injection vs SwiftUI environment/manual DI. |
| SwiftUI `NavigationStack` | Compose Navigation (`NavHost`) | Type-safe routes with deep-link support for `loci://locus/{id}`. |
| Swift Concurrency (`async`/`await`) | Kotlin Coroutines (`suspend`, `launch`) | Structured concurrency in both. `viewModelScope` for ViewModel-scoped work. |

---

## 3. Story Count and Progress

The Android implementation spans **12 user stories** (US-153 through US-164):

| Story | Title | Status |
|-------|-------|--------|
| US-153 | Project scaffold (Kotlin, Compose, Hilt, Room) | Completed |
| US-154 | Core services (location, audio, speech, geofencing) | Completed |
| US-155 | UI foundation (Material 3, navigation, components) | Completed |
| US-156 | Main screens (Map, List, Recording, Detail, Search, Settings, Auth, Onboarding) | Completed |
| US-157 | Utility classes (constants, network, security, sanitizer, Haversine) | Completed |
| US-158 | Security hardening (encrypted storage, cert pinning, biometric, input validation) | Completed |
| US-159 | Performance optimization (lazy loading, caching, WorkManager sync) | Completed |
| US-160 | UX polish (animations, haptics, accessibility, error handling) | Completed |
| US-161 | Supabase integration (auth, sync, storage) | Completed |
| US-162 | CI/CD (GitHub Actions build, lint, test pipeline) | Remaining |
| US-163 | Family sharing (household creation, join, member management) | Remaining |
| US-164 | Monetization (Google Play Billing, tier enforcement) | Remaining |

**Summary**: 9 of 12 stories completed. 3 remaining (CI/CD, family sharing, monetization).

---

## 4. Android-Specific Considerations

### Background Location and Doze Mode

Android enforces strict background execution limits starting with Android 8.0 (Oreo) and further tightened by Doze mode:

- **Foreground service required** to keep the microphone on when the app goes to the background while recording (`RecordingForegroundService`). Geofences need no service: Play Services wakes the app.
- **WorkManager** is the only reliable mechanism for deferred background work under Doze. `SyncWorker` uses `CoroutineWorker` with network constraints and exponential backoff (3 retries, 15-minute periodic interval).
- **Boot receiver** (`BootReceiver`) re-registers geofences after a reboot or a change of location provider, since Android drops them in both cases.
- `ACCESS_BACKGROUND_LOCATION` permission requires a separate runtime prompt (Android 11+) with justification. `RemindersScreen` shows the disclosure and asks for foreground, then background, then notifications.

### Notification Channels

Android 8.0+ requires notification channels. Lociate defines three:

1. **Geofence** (`geofence_channel`): Proximity alerts when entering a locus radius. High importance.
2. **Sync** (`sync_channel`): Background sync status updates. Low importance.
3. **Recording** (`recording_channel`): Foreground service notification during active recording. Default importance.

### Geofence Limit

Android supports **100 simultaneous geofences** per app (vs iOS's 20). One is reserved, so up to 99 notes are monitored and most users never need rotation. With more, the nearest 99 are chosen and the reserved geofence covers an area around the user; leaving it picks the nearest notes again.

`GeofenceService.reconcile` compares the notes with `GeofenceRegistry`, which records what is registered because Play Services cannot list it. It then removes and adds only the difference. `LocusRepository` requests this after every save, archive and delete, and `GeofenceRegistrationWorker` retries it on failure. `GeofenceEventHandler` checks each note again before notifying: archived and deleted notes stay quiet, as do notes from the last 30 minutes and notes that rang in the last 4 hours. During quiet hours (`AlertSettings`) it holds the reminder, and `HeldAlertsWorker` delivers it when they end. With place alerts turned off no geofences are registered.

### Foreground Services

Android requires a persistent notification for foreground services. One is defined:

- **RecordingForegroundService**: Active for as long as `AudioRecorderService.isRecording`, because Android silences the microphone of a background app without it.

It uses `ServiceCompat.startForeground()` with `FOREGROUND_SERVICE_TYPE_MICROPHONE`.

### PendingIntent Security

All `PendingIntent` instances use `FLAG_IMMUTABLE` to prevent intent mutation attacks. Deep-link intents are validated by `DeepLinkValidator` to prevent injection of malicious URIs.

---

## 5. Minimum API Level

**Minimum SDK**: 26 (Android 8.0 Oreo)

**Rationale**:

- **Notification channels**: Required for the three-channel notification strategy. No fallback on API < 26.
- **Foreground service types**: Needed for the recording foreground service.
- **Adaptive icons**: Consistent launcher icon presentation.
- **Autofill framework**: Better auth UX for sign-in flows.
- **Wide color gamut and font APIs**: Material 3 theming support.
- **Device coverage**: Android 8.0+ covers approximately 95%+ of active devices (per Google Play distribution data), making this a practical floor with minimal user exclusion.
- **AndroidX Security (EncryptedSharedPreferences)**: Requires API 23+, but API 26 aligns with the broader feature requirements above.

**Target SDK**: 35 (latest stable at time of development).

---

## 6. Shared Backend

**No backend changes are required for Android support.**

The Android app connects to the same self-hosted Supabase instance as iOS:

- **PostgreSQL + PostGIS**: Same spatial queries, same RLS policies, same schema.
- **Supabase Auth**: Email/password auth works identically. Google Sign-In replaces Apple Sign In as the social provider on Android, but both are handled by Supabase Auth's provider abstraction.
- **Supabase Storage**: Same M4A audio file bucket and path structure. Files uploaded from Android are playable on iOS and vice versa.
- **PostgREST API**: The `supabase-kt` SDK generates the same REST calls as `supabase-swift`. No API changes needed.
- **Edge Functions**: The Node.js/Hono edge functions (auth rate limiting, etc.) are platform-agnostic and serve both clients.
- **Sync protocol**: Same conflict resolution strategy (remote-wins for unmodified local records, local-wins for locally modified records). `SyncRepository` implements this matching the iOS `SyncService`.

The only platform-specific backend consideration is push notifications: Android uses FCM instead of APNS. If server-triggered push is added, the Supabase edge functions would need to support both delivery channels.

---

## Project Structure

```
android/
├── ARCHITECTURE.md                 # This file
├── build.gradle.kts                # Root Gradle config (Kotlin DSL)
├── settings.gradle.kts             # Module and plugin management
├── gradle.properties               # Gradle and Android properties
├── gradle/                         # Gradle wrapper, versions, hardcoded-strings check
└── app/
    └── src/main/java/app/lociate/android/
        ├── LociateApplication.kt   # @HiltAndroidApp entry point
        ├── data/
        │   ├── local/
        │   │   ├── LociateDatabase.kt      # Room database definition
        │   │   ├── dao/                     # LocusDao, HouseholdDao
        │   │   ├── entity/                  # LocusEntity, HouseholdEntity
        │   │   └── converter/               # EntityMapper (domain <-> entity)
        │   ├── remote/
        │   │   ├── SupabaseClient.kt        # Supabase-kt SDK configuration
        │   │   ├── api/                     # AuthGateway, AuthRepository, ProfileRepository, SyncRepository
        │   │   └── dto/                     # LocusDto (wire format)
        │   └── repository/
        │       └── LocusRepositoryImpl.kt   # Room-backed repository
        ├── di/
        │   ├── AppModule.kt                 # Services, utilities
        │   ├── DatabaseModule.kt            # Room, DAOs
        │   └── RepositoryModule.kt          # Repository bindings
        ├── domain/
        │   ├── model/                       # Locus, LocusCategory, Household
        │   └── repository/                  # LocusRepository interface
        ├── service/
        │   ├── LocationService.kt           # FusedLocationProviderClient
        │   ├── GeofenceService.kt           # GeofencingClient (100 limit)
        │   ├── GeofenceBroadcastReceiver.kt # Geofence transition handler
        │   ├── AudioRecorderService.kt      # MediaRecorder (M4A/AAC)
        │   ├── AudioPlayerService.kt        # MediaPlayer with StateFlow
        │   ├── AudioCacheManager.kt         # LRU cache (100MB)
        │   ├── SpeechRecognitionService.kt  # On-device STT
        │   ├── SyncWorker.kt               # WorkManager background sync
        │   ├── BootReceiver.kt             # Geofence re-registration
        │   └── RecordingForegroundService.kt
        ├── ui/
        │   ├── MainActivity.kt             # Edge-to-edge, Hilt
        │   ├── theme/                      # Colors, type and shapes
        │   ├── navigation/                 # LociateNavHost, routes
        │   ├── screen/
        │   │   ├── map/                    # MapScreen, MapViewModel
        │   │   ├── record/                 # RecordingScreen, RecordingViewModel
        │   │   ├── detail/                 # LocusDetailScreen, LocusDetailViewModel
        │   │   ├── search/                 # SearchScreen
        │   │   ├── archive/                # Archived notes, restore and delete
        │   │   ├── settings/               # SettingsScreen
        │   │   ├── auth/                   # Sign in, sign up, password reset
        │   │   ├── onboarding/             # OnboardingScreen (first launch only)
        │   │   ├── reminders/              # Permission setup for proximity reminders
        │   │   └── household/              # Create, join and members
        │   └── component/
        │       ├── AudioWaveform.kt        # Canvas-based waveform
        │       ├── BackTopBar.kt           # Title and back, on every screen that is no tab
        │       ├── CategoryBadge.kt        # Category symbol on its own color
        │       ├── CategoryChips.kt        # The category filter and the category choice
        │       ├── EmptyStateView.kt       # Empty states, and the brand mark
        │       ├── ErrorBanner.kt          # Animated error display
        │       ├── LociateMapView.kt       # Google Maps Compose
        │       ├── RecordButton.kt         # The one way to start and stop recording
        │       ├── ScreenFrame.kt          # Reading width, scrolling and keyboard padding
        │       ├── SettingsRows.kt         # Section titles, switches and links
        │       └── SkeletonView.kt         # Loading placeholders
        └── util/
            ├── AppConstants.kt             # Tier limits, geofence config
            ├── NetworkMonitor.kt           # ConnectivityManager + StateFlow
            ├── SecurePreferences.kt        # EncryptedSharedPreferences
            ├── InputSanitizer.kt           # XSS prevention, validation
            └── HaversineDistance.kt         # Distance calculations
```

## Interface Rules

- **Colors, type and shapes** come only from `ui/theme`. `colors.xml` repeats the few that the splash screen, the notifications and the widget need before Compose runs. The brand blue is the same on every phone: wallpaper colors are not used. `ThemeTest` checks the contrast of every pair in both schemes and that the two files agree.
- **The typeface** is Overpass (SIL Open Font License), in `res/font`. Its license is in Settings, with the others.
- **Strings** live in `strings.xml`. `./gradlew :app:checkHardcodedStrings` looks for text written in Kotlin; `lintDebug` runs it first, and also fails on unused strings. Debug builds include the en-XA pseudolocale: choose it as the phone's language to find text that is cut off.
- **Insets** are consumed once, by `LociateNavHost`. A screen with a top bar leaves the status bar to the bar. A screen with a text field scrolls and pads for the keyboard.
- **Every route** is opened from the interface by `AppScreensTest`, which also presses everything clickable in Settings, Sign in and the note, and fails if nothing changes. A new screen needs a line in its walk.

## Room Schema Changes

Bump `version` in `LociateDatabase`, add a migration to `LociateDatabaseMigrations.ALL`, build once, and commit the new JSON under `app/schemas`. `LociateDatabaseMigrationTest` runs on the JVM with `testDebugUnitTest` and checks the result against that JSON.
