/**
 * US-339: fails the build when text a user can see is written in Kotlin instead of
 * res/values/strings.xml, where it cannot be translated. Android's own HardcodedText check only
 * reads XML, and Lociate has no XML screens.
 *
 * Reads ui/, widget/ and every file that builds a notification. Runs before Android Lint, and
 * on its own with: ./gradlew checkHardcodedStrings
 */
@CacheableTask
abstract class CheckHardcodedStrings : DefaultTask() {

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val sources: ConfigurableFileCollection

    @get:OutputFile
    abstract val report: RegularFileProperty

    @TaskAction
    fun check() {
        val files = sources.files.filter { it.isShown() }
        val found = files.sortedBy { it.path }.flatMap { file ->
            file.readText().withoutComments().lines().mapIndexedNotNull { index, line ->
                val text = line.literals().firstOrNull { it.isText() }
                if (text == null || NOT_SHOWN.any { it.containsMatchIn(line) }) {
                    null
                } else {
                    "${file.path}:${index + 1}: \"$text\""
                }
            }
        }
        report.get().asFile.writeText(found.joinToString("\n", postfix = "\n"))
        // Moving the sources must not turn this into a check of nothing.
        if (files.size < MINIMUM_FILES) {
            throw GradleException("Only ${files.size} files to check. Have the sources moved?")
        }
        if (found.isNotEmpty()) {
            throw GradleException(
                "Text written in Kotlin. Move it to strings.xml, or, if no user can see it, " +
                    "add the way it is used to NOT_SHOWN:\n" + found.joinToString("\n")
            )
        }
    }

    private fun File.isShown(): Boolean {
        val path = invariantSeparatorsPath
        return "/android/ui/" in path || "/android/widget/" in path ||
            NOTIFICATION.containsMatchIn(readText())
    }

    /** Blanked rather than removed, so that line numbers stay right. */
    private fun String.withoutComments(): String = CODE.replace(this) { match ->
        if (match.value.startsWith("/")) match.value.replace(ANYTHING, " ") else match.value
    }

    private fun String.literals(): List<String> =
        LITERAL.findAll(this).map { it.value.trim('"') }.toList()

    /** Two letters in a row once "$name" and "${name}" are gone. "$a, $b" has none. */
    private fun String.isText(): Boolean = LETTERS.containsMatchIn(replace(TEMPLATE, ""))

    private companion object {
        const val MINIMUM_FILES = 40

        val NOTIFICATION = Regex("""NotificationCompat\.|NotificationChannel\(""")
        val LITERAL = Regex("\"{3}[\\s\\S]*?\"{3}|\"(?:\\\\.|[^\"\\\\\n])*\"")
        val CODE = Regex("""/\*[\s\S]*?\*/|//[^\n]*|""" + LITERAL.pattern)
        val TEMPLATE = Regex("""\$\{[^}]*}|\$\w+""")
        val LETTERS = Regex("""\p{L}{2}""")
        val ANYTHING = Regex("""[^\n]""")

        /** Where a literal is for the machine or the developer. */
        val NOT_SHOWN = listOf(
            // Keys, ids and alphabets: one word, never a sentence or a name.
            """const val [A-Z_]+ = "(?:[a-z0-9_.]+|[A-Z0-9_.]+|app\.lociate\.[\w.]+)"""",
            """\w*[dD]ata\["[a-z_]+"]|mapOf\("[a-z_]+" to \w+\.""",
            """Timber\.\w+\(|CrashReporting\.""",
            """(?:check|require)(?:NotNull)?\(.*\) \{|\berror\(""",
            """@Suppress(?:Lint)?\(""",
            // Compose's animation inspector.
            """\blabel = """",
            // Navigation, links and intents.
            """Screen\("[a-z_/{}A-Z-]+"\)|"detail/\$""",
            """navArgument\(|\.getString\("|\.get<\w+>\("""",
            """Uri\.(?:parse|fromParts)\(|"https://""",
            """"[a-z]+/(?:[a-z.+-]+|\*)"""",
            """SaveableStateProvider\("app"\)""",
            // OpenType features and file names.
            """fontFeatureSettings = """",
            """"lociate-\$\{[^}]*}\.zip""""
        ).map(::Regex)
    }
}

val checkHardcodedStrings = tasks.register<CheckHardcodedStrings>("checkHardcodedStrings") {
    group = "verification"
    description = "Fails when text a user can see is not in strings.xml"
    sources.from(fileTree("src/main/java") { include("**/*.kt") })
    report.set(layout.buildDirectory.file("reports/hardcoded-strings.txt"))
}

tasks.matching { it.name == "lintDebug" }.configureEach { dependsOn(checkHardcodedStrings) }
