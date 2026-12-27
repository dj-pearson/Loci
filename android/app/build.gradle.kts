import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.hilt.android)
    alias(libs.plugins.ksp)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.ktlint)
}

// US-339: text in Kotlin that belongs in strings.xml. lintDebug runs it.
apply(from = rootProject.file("gradle/hardcoded-strings.gradle.kts"))

// Gradle auto-loads `gradle.properties`, but NOT `local.properties` — that file is
// only special to the Android SDK locator (`sdk.dir`). Every `findProperty` below
// therefore returned null no matter what `scripts/generate-secrets.sh --android`
// wrote, so the build silently used placeholder credentials and the release Maps-key
// guard could never be satisfied. Loading it explicitly is what makes the generated
// file actually reach the build.
val localProperties = Properties().apply {
    val file = rootProject.file("local.properties")
    if (file.exists()) {
        file.inputStream().use { load(it) }
    }
}

/**
 * Resolves a build secret: `local.properties` first, then `-P`/`gradle.properties`,
 * then the environment (which is how CI passes them without writing a file).
 */
fun secret(name: String, default: String = ""): String =
    localProperties.getProperty(name)
        ?: project.findProperty(name) as String?
        ?: System.getenv(name)
        ?: default

// US-197: the Google Services plugin hard-fails when google-services.json is
// missing, and that file is gitignored. Applying it conditionally keeps the build
// working for a contributor without Firebase credentials — FCM then degrades to a
// logged no-op at runtime (see PushRegistrationService.registerForPush).
val googleServicesJson = file("google-services.json")
if (googleServicesJson.exists()) {
    apply(plugin = "com.google.gms.google-services")
} else {
    logger.lifecycle(
        "google-services.json not found — Firebase Cloud Messaging is disabled in " +
            "this build. See android/google-services.json.example."
    )
}

// US-263: upload-key signing. The values come from the same places as every other
// secret (local.properties, -P, environment). `file()` resolves KEYSTORE_FILE
// against android/app/, which is where android-release.yml decodes the keystore.
val uploadKeystore = file(secret("KEYSTORE_FILE", "upload-keystore.jks"))
val uploadKeystorePassword = secret("KEYSTORE_PASSWORD")
val uploadKeyAlias = secret("KEY_ALIAS")
val uploadKeyPassword = secret("KEY_PASSWORD")
val missingSigningInputs = buildList {
    if (!uploadKeystore.exists()) add("KEYSTORE_FILE (looked for $uploadKeystore)")
    if (uploadKeystorePassword.isBlank()) add("KEYSTORE_PASSWORD")
    if (uploadKeyAlias.isBlank()) add("KEY_ALIAS")
    if (uploadKeyPassword.isBlank()) add("KEY_PASSWORD")
}

android {
    namespace = "app.lociate.android"
    compileSdk = 36

    defaultConfig {
        applicationId = "app.lociate.android"
        minSdk = 26
        targetSdk = 36
        // US-265: android-release.yml passes these with -P instead of editing this file.
        versionCode = (project.findProperty("appVersionCode") as String?)?.toInt() ?: 1
        versionName = project.findProperty("appVersionName") as String? ?: "1.0.0"

        testInstrumentationRunner = "app.lociate.android.HiltTestRunner"

        // Configuration — replace with actual values in local.properties (see
        // local.properties.example) or via scripts/generate-secrets.sh --android.
        buildConfigField("String", "SUPABASE_URL", "\"${secret("SUPABASE_URL", "https://your-supabase-url.com")}\"")
        buildConfigField("String", "SUPABASE_ANON_KEY", "\"${secret("SUPABASE_ANON_KEY", "your-anon-key")}\"")
        buildConfigField("String", "MAPS_API_KEY", "\"${secret("MAPS_API_KEY")}\"")
        // US-190: AndroidManifest.xml substitutes ${MAPS_API_KEY} into the
        // com.google.android.geo.API_KEY meta-data. Without this placeholder the
        // manifest merger fails and no variant can be assembled — the buildConfigField
        // above is only readable at runtime, it does not feed the manifest.
        manifestPlaceholders["MAPS_API_KEY"] = secret("MAPS_API_KEY")
        // RevenueCat's public Google key (goog_...). Its secret has its own name because
        // REVENUECAT_API_KEY is the Apple key. Empty leaves purchases unconfigured.
        buildConfigField(
            "String",
            "REVENUECAT_API_KEY",
            "\"${secret("REVENUECAT_ANDROID_API_KEY")}\""
        )
        // Certificate pinning (SPKI SHA-256 hashes, base64). Empty values disable pinning.
        buildConfigField("String", "CERT_PIN_HASH", "\"${secret("CERT_PIN_HASH")}\"")
        buildConfigField("String", "CERT_BACKUP_PIN_HASH", "\"${secret("CERT_BACKUP_PIN_HASH")}\"")
        // US-197: lets runtime code skip FCM work entirely rather than relying on a
        // caught exception when Firebase was never configured.
        buildConfigField("Boolean", "FCM_ENABLED", googleServicesJson.exists().toString())
        // US-199: crash reporting. An empty DSN disables Sentry cleanly.
        buildConfigField("String", "SENTRY_DSN", "\"${secret("SENTRY_DSN")}\"")

        javaCompileOptions {
            annotationProcessorOptions {
                arguments += mapOf(
                    "room.schemaLocation" to "$projectDir/schemas",
                    "room.incremental" to "true"
                )
            }
        }
    }

    signingConfigs {
        if (missingSigningInputs.isEmpty()) {
            create("release") {
                storeFile = uploadKeystore
                storePassword = uploadKeystorePassword
                keyAlias = uploadKeyAlias
                keyPassword = uploadKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Null when the keystore is absent; verifyReleaseSigning below then stops
            // any task that would produce an unsigned artifact.
            signingConfig = signingConfigs.findByName("release")
            // The Maps key guard is NOT here — it is attached to the release tasks
            // further down this file. A `release { }` block is evaluated on every
            // Gradle invocation, so throwing from it broke `lintDebug` and
            // `assembleDebug` as well.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        debug {
            isDebuggable = true
            applicationIdSuffix = ".debug"
            // US-339: adds the en-XA and ar-XB languages, which show text that is not in
            // strings.xml and layouts that a longer or right-to-left language would break.
            isPseudoLocalesEnabled = true
            if (secret("MAPS_API_KEY").isBlank()) {
                logger.warn(
                    "MAPS_API_KEY is not set — the map screen will render blank in this " +
                        "debug build. See android/local.properties.example."
                )
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    lint {
        // US-339: text belongs in strings.xml, and strings.xml holds only what is used.
        error += setOf("HardcodedText", "UnusedResources")
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
    }

    // US-316: MigrationTestHelper reads the exported schema JSON from assets, and
    // Robolectric only sees the assets of the variant under test. Debug, not main, so
    // a release build never ships them.
    sourceSets {
        getByName("debug") {
            assets.srcDirs("$projectDir/schemas")
        }
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }

    ksp {
        arg("room.schemaLocation", "$projectDir/schemas")
    }
}

// US-190/US-310: a release build with no Maps key ships a permanently blank map, and
// one with a missing or placeholder Supabase value can never sign in or sync. Neither
// may reach the store, so both fail the build. The check has to be attached to the release
// tasks rather than written inside `buildTypes { release { } }`: that block is
// evaluated during configuration on *every* invocation, so the throw fired for
// `lintDebug` and `assembleDebug` too and took the whole Android CI job down with it.
//
// Reading the properties out here, into plain values, keeps the task action free of
// any reference to `project` — a requirement for the configuration cache.
val mapsKeyGuardBypassed = project.hasProperty("allowMissingMapsKey")
val missingReleaseSecrets: List<String> = buildList {
    fun looksUnset(value: String) = value.isBlank() ||
        value.startsWith("your-") || "your-supabase-url" in value || "your-project" in value ||
        value.startsWith("ci-placeholder")

    val supabaseUrl = secret("SUPABASE_URL")
    if (looksUnset(supabaseUrl) || !supabaseUrl.startsWith("https://")) add("SUPABASE_URL")
    if (looksUnset(secret("SUPABASE_ANON_KEY"))) add("SUPABASE_ANON_KEY")
    if (!mapsKeyGuardBypassed && looksUnset(secret("MAPS_API_KEY"))) add("MAPS_API_KEY")
}

// US-332: with a single pin, the next change of certificate would lock every installed app
// out of the server until its user updates it.
val isPinWithoutBackup =
    secret("CERT_PIN_HASH").isNotBlank() && secret("CERT_BACKUP_PIN_HASH").isBlank()

// `preReleaseBuild` runs before anything else in a release build, so this fails fast
// rather than after a full minified package has been produced. The two lifecycle
// tasks are belt-and-braces in case a future AGP renames it.
tasks.matching {
    it.name in setOf("preReleaseBuild", "assembleRelease", "bundleRelease")
}.configureEach {
    doFirst {
        if (missingReleaseSecrets.isNotEmpty()) {
            throw GradleException(
                "Missing or placeholder release values: ${missingReleaseSecrets.joinToString()}. " +
                    "Set them in android/local.properties (see local.properties.example) or run " +
                    "scripts/generate-secrets.sh --android. SUPABASE_URL must be https. " +
                    "-PallowMissingMapsKey skips only the MAPS_API_KEY check, for a " +
                    "non-shippable build."
            )
        }
        if (isPinWithoutBackup) {
            throw GradleException(
                "CERT_PIN_HASH is set without CERT_BACKUP_PIN_HASH. Set a backup pin, or " +
                    "leave both empty to turn pinning off. See local.properties.example."
            )
        }
    }
}

// US-263: Play rejects an unsigned bundle only after the whole build and upload have
// run, so refuse to make one. This hangs off the tasks that shrink and package a
// release, not off configuration, so lintDebug, assembleDebug and lintRelease never
// need a keystore. -PallowUnsignedRelease is for a local R8 check.
val unsignedReleaseAllowed = project.hasProperty("allowUnsignedRelease")
val verifyReleaseSigning = tasks.register("verifyReleaseSigning") {
    group = "verification"
    description = "Fails when a release would be packaged without the upload key."
    val missing = missingSigningInputs
    val allowed = unsignedReleaseAllowed
    doLast {
        if (missing.isNotEmpty() && !allowed) {
            throw GradleException(
                "Release signing is not configured. Missing: ${missing.joinToString()}. " +
                    "Set them in the environment or android/local.properties, or pass " +
                    "-PallowUnsignedRelease for a build that will not be shipped."
            )
        }
    }
}
tasks.matching {
    it.name in setOf(
        "minifyReleaseWithR8",
        "packageRelease",
        "signReleaseBundle",
        "assembleRelease",
        "bundleRelease"
    )
}.configureEach {
    dependsOn(verifyReleaseSigning)
}

// US-269: existing findings are frozen in the baseline so the check can block new ones
// without reformatting the tree. After a deliberate cleanup, regenerate it with
// `./gradlew ktlintGenerateBaseline`.
ktlint {
    version.set("1.5.0")
    android.set(true)
    baseline.set(file("config/ktlint/baseline.xml"))
    filter {
        exclude { it.file.invariantSeparatorsPath.contains("/build/") }
    }
}

dependencies {
    // Compose BOM
    val composeBom = platform(libs.compose.bom)
    implementation(composeBom)
    androidTestImplementation(composeBom)

    implementation(libs.compose.ui)
    implementation(libs.compose.ui.graphics)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3)
    implementation(libs.compose.material.icons)
    implementation(libs.compose.animation)
    debugImplementation(libs.compose.ui.tooling)
    debugImplementation(libs.compose.ui.test.manifest)

    // Launch screen before Android 12, and the hand-over to the app from 12 on.
    implementation(libs.core.splashscreen)

    // Lifecycle
    implementation(libs.lifecycle.runtime)
    implementation(libs.lifecycle.viewmodel)
    implementation(libs.lifecycle.service)

    // Navigation
    implementation(libs.navigation.compose)

    // Hilt DI
    implementation(libs.hilt.android)
    ksp(libs.hilt.compiler)
    implementation(libs.hilt.navigation)

    // Room Database
    implementation(libs.room.runtime)
    implementation(libs.room.ktx)
    ksp(libs.room.compiler)

    // DataStore & Security
    implementation(libs.datastore)
    implementation(libs.security.crypto)
    implementation(libs.biometric)
    // US-212: BiometricPrompt needs a FragmentActivity host, so MainActivity
    // extends FragmentActivity rather than ComponentActivity.
    implementation(libs.fragment.ktx)

    // Location
    implementation(libs.play.services.location)

    // Maps
    implementation(libs.maps.compose)
    implementation(libs.maps.compose.utils)
    implementation(libs.play.services.maps)

    // Audio/Media
    implementation(libs.media3.exoplayer)
    implementation(libs.media3.ui)

    // Supabase
    implementation(libs.supabase.auth)
    implementation(libs.supabase.postgrest)
    implementation(libs.supabase.storage)

    // Ktor (OkHttp engine lets SupabaseClient install the cert pinner)
    implementation(libs.ktor.okhttp)
    implementation(libs.ktor.content.negotiation)
    implementation(libs.ktor.serialization)

    // OkHttp (used by CertificatePinning)
    implementation(libs.okhttp)

    // Serialization
    implementation(libs.serialization.json)

    // Coroutines
    implementation(libs.coroutines.android)
    implementation(libs.coroutines.play.services)

    // WorkManager
    implementation(libs.work.runtime)
    implementation(libs.hilt.work)
    ksp(libs.hilt.work.compiler)

    // Subscriptions. RevenueCat pulls in the Play Billing library it supports.
    implementation(libs.revenuecat)

    // US-213: Glance home-screen widget. The tier table advertises a widget on
    // both platforms, but only iOS had one.
    implementation(libs.glance.appwidget)
    implementation(libs.glance.material3)

    // Image Loading
    implementation(libs.coil.compose)

    // Logging
    implementation(libs.timber)

    // US-197: Firebase Cloud Messaging. The dependency compiles without
    // google-services.json; only the generated config resources are missing, which
    // PushRegistrationService handles.
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.messaging)

    // US-199: crash reporting. SDK only — the Sentry Gradle plugin would need
    // SENTRY_AUTH_TOKEN at build time, which no contributor should require.
    implementation(libs.sentry.android)

    // Unit Testing
    testImplementation(libs.junit)
    testImplementation(libs.mockk)
    testImplementation(libs.truth)
    testImplementation(libs.turbine)
    testImplementation(libs.ktor.client.mock)
    testImplementation(libs.coroutines.test)
    testImplementation(libs.core.testing)
    testImplementation(libs.room.testing)
    // US-203: DeepLinkValidator uses android.net.Uri, which needs a real Android
    // runtime. Robolectric provides one on the JVM so the URI contract is covered
    // by fast unit tests rather than only by instrumented ones.
    testImplementation(libs.robolectric)
    // US-311/US-316: workers, migrations and Compose screens run on the JVM, because
    // no CI job starts an emulator.
    testImplementation(libs.test.core)
    testImplementation(libs.test.ext.junit)
    testImplementation(libs.work.testing)
    testImplementation(libs.hilt.android.testing)
    kspTest(libs.hilt.compiler)
    testImplementation(composeBom)
    testImplementation(libs.compose.ui.test.junit4)

    // Android Testing — US-192: hilt-android-testing supplies HiltTestApplication,
    // which the custom runner in app/src/androidTest returns from newApplication().
    // Without it the runner cannot exist and connectedAndroidTest fails to configure.
    androidTestImplementation(libs.espresso)
    androidTestImplementation(libs.test.runner)
    androidTestImplementation(libs.test.rules)
    androidTestImplementation(libs.test.core)
    androidTestImplementation(libs.test.ext.junit)
    androidTestImplementation(libs.compose.ui.test.junit4)
    androidTestImplementation(libs.truth)
    androidTestImplementation(libs.hilt.android)
    androidTestImplementation(libs.hilt.android.testing)
    androidTestImplementation(libs.work.testing)
    kspAndroidTest(libs.hilt.compiler)
}

// Lint reads the sources Hilt generates for the tests but does not wait for them, so running both in
// one build could stop with "Unexpected failure during lint analysis".
listOf("DebugUnitTest", "DebugAndroidTest").forEach { variant ->
    tasks.matching { it.name == "lintAnalyze$variant" }.configureEach {
        mustRunAfter(tasks.matching { it.name.startsWith("hilt") && it.name.endsWith(variant) })
    }
}
