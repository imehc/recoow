package imehc.recoow

import android.graphics.Bitmap
import androidx.activity.ComponentActivity
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.unit.Density
import androidx.test.platform.app.InstrumentationRegistry
import imehc.recoow.core.designsystem.RecoowTheme
import imehc.recoow.core.domain.sync.*
import imehc.recoow.feature.home.HomeScreen
import imehc.recoow.feature.settings.HomeSyncStatusAction
import imehc.recoow.feature.settings.R as SettingsR
import java.io.File
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

/** 只注入界面状态，不连接服务器，也不修改已有记录和偏好。 */
@OptIn(ExperimentalCoroutinesApi::class)
class HomeSyncPresentationTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>(UnconfinedTestDispatcher())

    @Test fun homeStatusTracksWorkAndKeepsDetailsAvailableWhileSyncing() {
        var state by mutableStateOf(SyncState(loaded = true))
        var dark by mutableStateOf(false)
        var large by mutableStateOf(false)
        var requested = 0
        var openedAccount = false
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, if (large) 1.5f else 1f)) {
                RecoowTheme(darkTheme = dark) {
                    HomeScreen(syncAction = { HomeSyncStatusAction(state, { requested++ }, { openedAccount = true }, { _, _ -> }) })
                }
            }
        }
        compose.onNodeWithTag("home_sync_status").assertDoesNotExist()
        compose.runOnIdle { state = state.copy(connection = SyncConnection("https://example.com", "test", "test"),
            enabled = true, lastSuccessAt = 1_796_000_000_000) }
        assertStatus(SettingsR.string.account_sync_done)
        compose.runOnIdle { state = state.copy(pending = 2, pendingMedia = 1) }
        assertStatus(SettingsR.string.account_sync_waiting)
        capture("home-sync-pending.png")
        compose.onNodeWithTag("home_sync_status").performClick()
        compose.onNodeWithTag("home_sync_now").performClick()
        compose.runOnIdle {
            assertEquals(1, requested)
            state = state.copy(running = true, stage = SyncStage.UPLOADING)
        }
        compose.onNodeWithTag("home_sync_now").assertIsNotEnabled()
        compose.onNodeWithText(compose.activity.getString(SettingsR.string.sync_uploading)).assertIsDisplayed()
        capture("home-sync-uploading.png")
        compose.runOnIdle { dark = true; large = true }
        capture("home-sync-large-dark.png")
        compose.onNodeWithTag("home_sync_account").performScrollTo().performClick()
        compose.runOnIdle { assertTrue(openedAccount); state = state.copy(stage = SyncStage.IDLE, pending = 0, pendingMedia = 0) }
        // 非同步的账号操作仍然忙碌，但首页不能误报正在同步。
        assertStatus(SettingsR.string.account_sync_done)
        compose.runOnIdle { state = state.copy(running = false, enabled = false) }
        assertStatus(SettingsR.string.home_sync_disabled)
        capture("home-sync-disabled.png")
        compose.runOnIdle { state = state.copy(enabled = true, problem = SyncProblem.CONNECTION) }
        assertStatus(SettingsR.string.home_sync_retry)
        compose.runOnIdle { state = state.copy(problem = null, conflicts = listOf(RecordConflict("diary_entries", "test", "{}", "{}", 1))) }
        compose.onNodeWithTag("home_sync_status").performClick()
        compose.onNodeWithTag("home_sync_conflicts").performScrollTo().performClick()
        compose.onNodeWithText(compose.activity.getString(SettingsR.string.sync_keep_local)).assertIsDisplayed()
        capture("home-sync-conflicts.png")
        compose.runOnIdle {
            openedAccount = false
            state = SyncState(loaded = true, problem = SyncProblem.AUTHENTICATION, reconnectEndpoint = "https://example.com/")
        }
        assertStatus(SettingsR.string.account_login)
        compose.onNodeWithText(compose.activity.getString(SettingsR.string.sync_error_device_token_invalid)).assertIsDisplayed()
        compose.onNodeWithTag("home_sync_now").assertDoesNotExist()
        compose.onNodeWithTag("home_sync_account").performScrollTo().performClick()
        compose.runOnIdle {
            assertTrue(openedAccount)
            state = SyncState(loaded = true)
        }
        compose.onNodeWithTag("home_sync_status").assertDoesNotExist()
    }

    private fun assertStatus(status: Int) {
        compose.onNodeWithTag("home_sync_status").assertContentDescriptionEquals(
            compose.activity.getString(SettingsR.string.home_sync_accessibility, compose.activity.getString(status)))
    }

    private fun capture(name: String) {
        compose.waitForIdle()
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val directory = File(instrumentation.targetContext.getExternalFilesDir(null), "home-sync-review").apply { mkdirs() }
        instrumentation.uiAutomation.takeScreenshot().let { bitmap ->
            File(directory, name).outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            bitmap.recycle()
        }
    }
}
