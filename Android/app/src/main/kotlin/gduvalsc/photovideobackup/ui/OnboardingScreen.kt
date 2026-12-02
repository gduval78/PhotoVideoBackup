package gduvalsc.photovideobackup.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.filled.SdCard
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import gduvalsc.photovideobackup.R

@Composable
fun OnboardingScreen(onDone: () -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        // On a short screen (razr cover display) the five highlights were hidden under the fold with no hint
        // that the page scrolls: tighter layout + a down arrow while there is more to see.
        val short = maxHeight < ShortHeight
        Column(Modifier.fillMaxSize().padding(if (short) 16.dp else 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            val scroll = rememberScrollState()
            Box(Modifier.weight(1f).fillMaxWidth()) {
                Column(
                    Modifier.fillMaxSize().verticalScroll(scroll),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    if (!short) {
                        Icon(Icons.Default.Storage, null, Modifier.size(72.dp), tint = MaterialTheme.colorScheme.primary)
                        Spacer(Modifier.height(16.dp))
                    }
                    Text(stringResource(R.string.app_name), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.height(if (short) 4.dp else 8.dp))
                    Text(stringResource(R.string.onboarding_tagline), textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Spacer(Modifier.height(if (short) 12.dp else 28.dp))
                    Bullet(Icons.Default.Storage, stringResource(R.string.onboarding_destinations), short)
                    Bullet(Icons.Default.VerifiedUser, stringResource(R.string.onboarding_verified), short)
                    Bullet(Icons.Default.Lock, stringResource(R.string.onboarding_no_overwrite), short)
                    Bullet(Icons.Default.SdCard, stringResource(R.string.onboarding_sources), short)
                    Bullet(Icons.Default.AccountCircle, stringResource(R.string.onboarding_no_account), short)
                    if (short) Spacer(Modifier.height(20.dp))   // room for the arrow below the last line
                }
                if (scroll.canScrollForward) {
                    Icon(
                        Icons.Default.KeyboardArrowDown, null,
                        Modifier.align(Alignment.BottomCenter).size(28.dp).background(MaterialTheme.colorScheme.background.copy(alpha = 0.85f), CircleShape),
                        tint = MaterialTheme.colorScheme.primary,
                    )
                }
            }
            Button(onClick = onDone, modifier = Modifier.fillMaxWidth()) { Text(stringResource(R.string.get_started)) }
        }
    }
}

@Composable
private fun Bullet(icon: ImageVector, text: String, short: Boolean = false) {
    Row(Modifier.fillMaxWidth().padding(vertical = if (short) 4.dp else 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(if (short) 22.dp else 28.dp))
        Spacer(Modifier.width(if (short) 12.dp else 16.dp))
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}
