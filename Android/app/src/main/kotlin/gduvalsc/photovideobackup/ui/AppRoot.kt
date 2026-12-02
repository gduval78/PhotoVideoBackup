package gduvalsc.photovideobackup.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.ui.Alignment
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import gduvalsc.photovideobackup.Prefs
import gduvalsc.photovideobackup.Pro
import gduvalsc.pvb.core.ProfileRules
import gduvalsc.photovideobackup.R

/** Widest a screen's content gets: on a tablet it is centred instead of stretched to the bezels. */
private val MaxContentWidth = 640.dp

/** Landscape tablets (and any window wider than tall and 900 dp+) get a wider column than portrait. */
@Composable
internal fun contentMaxWidth(): androidx.compose.ui.unit.Dp {
    val c = androidx.compose.ui.platform.LocalConfiguration.current
    return if (c.screenWidthDp > c.screenHeightDp && c.screenWidthDp >= 900) 840.dp else MaxContentWidth
}

/** Centres [content] in a column at most [MaxContentWidth] wide, clear of side cutouts. */
@Composable
private fun CenteredContent(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(
        modifier.fillMaxSize().windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Horizontal)),
        contentAlignment = Alignment.TopCenter,
    ) { Box(Modifier.widthIn(max = contentMaxWidth()).fillMaxSize()) { content() } }
}

/**
 * Screen-level chrome switches. [hideTabs] is raised by full-screen confirmations ("Ready to back up?") so the
 * tab bar does not eat the height of a small screen (razr cover display, ~400 dp tall, 2026-12-02 test).
 */
internal object Chrome {
    var hideTabs by mutableStateOf(false)
}

/** Below this height (dp) a screen is "short": razr cover display, phone in landscape. */
internal val ShortHeight = 480.dp

private enum class Tab { BACKUP, BROWSE, HISTORY, SETTINGS }

/** Full-screen pages pushed over the tabs. */
private sealed interface Page {
    data object Paywall : Page
    data object Naming : Page
    data object Extensions : Page
    data object NewBackup : Page
    data class ProfileSettings(val profileId: String) : Page
    data object Diagnostic : Page
    data object Welcome : Page
    data class Report(val sessionId: String) : Page
}

@Composable
fun AppRoot() {
    var tab by rememberSaveable { mutableStateOf(Tab.BACKUP) }
    var page by androidx.compose.runtime.remember { mutableStateOf<Page?>(if (Prefs.onboardingDone) null else Page.Welcome) }

    BackHandler(enabled = page != null && page != Page.Welcome) { page = null }

    Surface(Modifier.fillMaxSize()) {
        val p = page
        if (p != null) {
            // Edge-to-edge: protect the top AND the bottom (3-button / gesture bar), otherwise the
            // page's last button sits under the system navigation (TestCircle report, 2026-11-20).
            CenteredContent(Modifier.statusBarsPadding().navigationBarsPadding()) {
                when (p) {
                    Page.Welcome -> OnboardingScreen { Prefs.onboardingDone = true; page = null }
                    Page.Paywall -> PaywallScreen { page = null }
                    Page.Naming -> NamingScreen { page = null }
                    Page.Extensions -> ExtensionsScreen { page = null }
                    Page.NewBackup -> NewBackupScreen(onClose = { page = null }, onPaywall = { page = Page.Paywall })
                    is Page.ProfileSettings -> ProfileSettingsScreen(p.profileId, onClose = { page = null }, onPaywall = { page = Page.Paywall })
                    Page.Diagnostic -> DiagnosticScreen { page = null }
                    is Page.Report -> ReportScreen(p.sessionId) { page = null }
                }
            }
        } else {
            Scaffold(
                bottomBar = {
                    if (!Chrome.hideTabs) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { NavigationBar(Modifier.widthIn(max = contentMaxWidth())) {
                        NavigationBarItem(tab == Tab.BACKUP, { tab = Tab.BACKUP }, { Icon(Icons.Default.Storage, null) }, label = { Text(stringResource(R.string.tab_backups)) })
                        NavigationBarItem(tab == Tab.BROWSE, { tab = Tab.BROWSE }, { Icon(Icons.Default.FolderOpen, null) }, label = { Text(stringResource(R.string.tab_browse)) })
                        NavigationBarItem(tab == Tab.HISTORY, { tab = Tab.HISTORY }, { Icon(Icons.Default.History, null) }, label = { Text(stringResource(R.string.history)) })
                        NavigationBarItem(tab == Tab.SETTINGS, { tab = Tab.SETTINGS }, { Icon(Icons.Default.Settings, null) }, label = { Text(stringResource(R.string.settings)) })
                    } }
                },
            ) { inner: PaddingValues ->
                CenteredContent(Modifier.padding(inner).statusBarsPadding().then(if (Chrome.hideTabs) Modifier.navigationBarsPadding() else Modifier)) {
                    when (tab) {
                        Tab.BACKUP -> BackupsScreen(
                            onPaywall = { page = Page.Paywall },
                            onNewBackup = { page = if (ProfileRules.canAdd(Prefs.profiles.size, Pro.isPro)) Page.NewBackup else Page.Paywall },
                            onProfileSettings = { page = Page.ProfileSettings(it) },
                        )
                        Tab.BROWSE -> BrowseScreen(onPaywall = { page = Page.Paywall })
                        Tab.HISTORY -> HistoryScreen(onOpen = { page = Page.Report(it) })
                        Tab.SETTINGS -> SettingsScreen(
                            onPaywall = { page = Page.Paywall }, onNaming = { page = Page.Naming },
                            onExtensions = { page = Page.Extensions },
                            onDiagnostic = { page = Page.Diagnostic }, onWelcome = { page = Page.Welcome },
                        )
                    }
                }
            }
        }
    }
}
