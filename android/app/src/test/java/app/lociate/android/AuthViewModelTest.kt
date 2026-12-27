package app.lociate.android

import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.ui.screen.auth.AuthMessage
import app.lociate.android.ui.screen.auth.AuthUiState
import app.lociate.android.ui.screen.auth.AuthViewModel
import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Before
import org.junit.Rule
import org.junit.Test

class AuthViewModelTest {

    @get:Rule
    val mainDispatcher = MainDispatcherRule()

    private lateinit var fixture: AuthFixture
    private lateinit var viewModel: AuthViewModel

    @Before
    fun setUp() {
        fixture = AuthFixture(CoroutineScope(Dispatchers.Unconfined))
        viewModel = AuthViewModel(fixture.repository)
    }

    private fun error(res: Int) = AuthUiState(error = AuthMessage.Text(res))

    @Test
    fun `success finishes the screen`() {
        viewModel.signIn("a@b.co", "pw")
        assertThat(viewModel.state.value).isEqualTo(AuthUiState(isDone = true))
    }

    @Test
    fun `failure stops the spinner and shows why`() {
        fixture.gateway.failure = AuthFailure.INVALID_CREDENTIALS
        viewModel.signIn("a@b.co", "pw")
        assertThat(viewModel.state.value).isEqualTo(error(R.string.invalid_credentials))
    }

    @Test
    fun `being offline gives a connectivity message`() {
        fixture.gateway.failure = AuthFailure.NETWORK
        viewModel.signIn("a@b.co", "pw")
        assertThat(viewModel.state.value).isEqualTo(error(R.string.auth_error_network))
    }

    @Test
    fun `a lockout says how long to wait`() {
        fixture.gateway.failure = AuthFailure.INVALID_CREDENTIALS
        repeat(6) { viewModel.signIn("a@b.co", "pw") }
        val message = viewModel.state.value.error as AuthMessage.Count
        assertThat(message.res).isEqualTo(R.plurals.auth_error_locked_out)
        assertThat(message.count).isAtLeast(1)
    }

    @Test
    fun `sign-up waits for the confirmation email`() {
        viewModel.signUp("Ana", " a@b.co ", "Str0ngEnough", "Str0ngEnough")
        assertThat(viewModel.state.value).isEqualTo(AuthUiState(linkSentTo = "a@b.co"))
    }

    @Test
    fun `weak or mismatched passwords never reach the server`() {
        viewModel.signUp("Ana", "a@b.co", "password", "password")
        assertThat(viewModel.state.value).isEqualTo(error(R.string.auth_error_weak_password))
        viewModel.signUp("Ana", "a@b.co", "Str0ngEnough", "different")
        assertThat(viewModel.state.value).isEqualTo(error(R.string.passwords_do_not_match))
        assertThat(fixture.gateway.signUpName).isNull()
    }

    @Test
    fun `a reset request ends on check your email`() {
        viewModel.requestPasswordReset("a@b.co")
        assertThat(viewModel.state.value).isEqualTo(AuthUiState(linkSentTo = "a@b.co"))
    }
}
