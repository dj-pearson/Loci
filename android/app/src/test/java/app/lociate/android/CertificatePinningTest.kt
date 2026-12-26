package app.lociate.android

import app.lociate.android.util.CertificatePinning
import com.google.common.truth.Truth.assertThat
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Test
import org.w3c.dom.Element

/** US-332 */
class CertificatePinningTest {

    private val pin = "C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M="
    private val backup = "diGVwiVYbubAI3RW4hB9xU8e/CH2GnkuvVFZE8zmgzI="

    private fun pinner(primary: String, backup: String) =
        CertificatePinning.createCertificatePinner("https://api.lociate.app", primary, backup)

    @Test
    fun bothPinsApplyToTheConfiguredHost() {
        val pins = pinner(pin, backup).findMatchingPins("api.lociate.app")
        assertThat(pins.map { it.toString() }).containsExactly("sha256/$pin", "sha256/$backup")
        assertThat(pinner(pin, backup).findMatchingPins("example.org")).isEmpty()
    }

    @Test
    fun withoutAPrimaryPinNothingIsPinned() {
        assertThat(pinner("", backup).pins).isEmpty()
        assertThat(pinner("", "").pins).isEmpty()
    }

    private fun cleartextHosts(variant: String): List<String> {
        val root = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/$variant/res/xml/network_security_config.xml")).documentElement
        val base = root.getElementsByTagName("base-config").item(0) as Element
        assertThat(base.getAttribute("cleartextTrafficPermitted")).isEqualTo("false")
        val domains = root.getElementsByTagName("domain")
        return (0 until domains.length).map { domains.item(it) as Element }
            .filter {
                (it.parentNode as Element).getAttribute("cleartextTrafficPermitted") == "true"
            }
            .map { it.textContent.trim() }
    }

    @Test
    fun onlyDebugBuildsTalkToAServerOnThisMachineWithoutTls() {
        assertThat(cleartextHosts("main")).isEmpty()
        assertThat(cleartextHosts("debug")).containsExactly("10.0.2.2", "localhost")
    }
}
