package imehc.recoow.feature.settings

import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext

fun interface DeviceAuthentication {
    fun verify(title: String, onVerified: () -> Unit)
}

private class AuthenticationAttempt(val onVerified: () -> Unit) {
    val cancellation = CancellationSignal()
}

@Composable
internal fun rememberDeviceAuthentication(subject: Any?): DeviceAuthentication {
    val context = LocalContext.current
    var attempt by remember(subject) { mutableStateOf<AuthenticationAttempt?>(null) }
    var credentialActivityOpen by rememberSaveable { mutableStateOf(false) }
    val credentialActivity = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        credentialActivityOpen = false
        val completed = attempt
        attempt = null
        if (result.resultCode == Activity.RESULT_OK) completed?.onVerified?.invoke()
    }
    DisposableEffect(subject) {
        onDispose {
            val abandoned = attempt
            attempt = null
            abandoned?.cancellation?.cancel()
        }
    }
    return DeviceAuthentication { title, onVerified ->
        if (attempt != null || credentialActivityOpen) return@DeviceAuthentication
        val keyguard = context.getSystemService(KeyguardManager::class.java)
        if (keyguard?.isDeviceSecure != true) {
            context.authenticationMessage(R.string.device_auth_screen_lock)
            return@DeviceAuthentication
        }
        val request = AuthenticationAttempt(onVerified)
        attempt = request
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                authenticateWithPrompt(context, title, request.cancellation) { success, cancelled ->
                    if (attempt === request) {
                        attempt = null
                        if (success) request.onVerified()
                        else if (!cancelled) context.authenticationMessage(R.string.device_auth_failed)
                    }
                }
            } else {
                val intent = credentialIntent(keyguard, title)
                if (intent == null) {
                    attempt = null
                    context.authenticationMessage(R.string.device_auth_screen_lock)
                } else {
                    credentialActivityOpen = true
                    credentialActivity.launch(intent)
                }
            }
        } catch (_: ActivityNotFoundException) {
            credentialActivityOpen = false
            attempt = null
            context.authenticationMessage(R.string.device_auth_failed)
        } catch (_: SecurityException) {
            credentialActivityOpen = false
            attempt = null
            context.authenticationMessage(R.string.device_auth_failed)
        }
    }
}

@Suppress("DEPRECATION")
private fun credentialIntent(keyguard: KeyguardManager, title: String): Intent? =
    keyguard.createConfirmDeviceCredentialIntent(title, null)

@RequiresApi(Build.VERSION_CODES.R)
private fun authenticateWithPrompt(context: Context, title: String, cancellation: CancellationSignal,
    onResult: (success: Boolean, cancelled: Boolean) -> Unit) {
    BiometricPrompt.Builder(context).setTitle(title)
        .setAllowedAuthenticators(Authenticators.BIOMETRIC_STRONG or Authenticators.DEVICE_CREDENTIAL)
        .build()
        .authenticate(cancellation, context.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                onResult(true, false)
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                onResult(false, errorCode == BiometricPrompt.BIOMETRIC_ERROR_CANCELED ||
                    errorCode == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED)
            }
        })
}

private fun Context.authenticationMessage(message: Int) {
    Toast.makeText(this, message, Toast.LENGTH_LONG).show()
}
