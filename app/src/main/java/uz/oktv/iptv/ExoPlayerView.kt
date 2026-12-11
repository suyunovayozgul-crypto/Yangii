package uz.oktv.iptv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.ui.PlayerView

/**
 * Video yuzasi. Birinchi kadr chizilguncha qora ekran o'rniga "MIROVOY TV" yuklanish ekrani ko'rinadi
 * (video kelmasa ham, faqat ovoz bo'lsa ham qora emas, brend ko'rinib turadi).
 */
@Composable
fun ExoPlayerView(
    player: Player,
    resizeMode: Int,
    modifier: Modifier = Modifier
) {
    // Ko'rsatilgan kadr allaqachon bor bo'lsa (to'liq ekranga o'tishda) yuklanish ekrani chiqmaydi
    var firstFrame by remember(player) {
        mutableStateOf(player.playbackState == Player.STATE_READY && player.videoSize.height > 0)
    }
    var buffering by remember(player) {
        mutableStateOf(player.playbackState == Player.STATE_BUFFERING)
    }

    DisposableEffect(player) {
        val listener = object : Player.Listener {
            override fun onRenderedFirstFrame() {
                firstFrame = true
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                buffering = playbackState == Player.STATE_BUFFERING
                if (playbackState == Player.STATE_IDLE) firstFrame = false
            }

            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                firstFrame = false
            }
        }
        player.addListener(listener)
        onDispose { player.removeListener(listener) }
    }

    BoxWithConstraints(modifier = modifier.background(Color.Black)) {
        AndroidView(
            factory = { context ->
                PlayerView(context).apply {
                    this.player = player
                    useController = false
                    this.resizeMode = resizeMode
                    setBackgroundColor(android.graphics.Color.BLACK)
                    setShutterBackgroundColor(android.graphics.Color.BLACK)
                }
            },
            update = { view ->
                if (view.player !== player) {
                    view.player = player
                }

                if (view.resizeMode != resizeMode) {
                    view.resizeMode = resizeMode
                }
            },
            modifier = Modifier.matchParentSize()
        )

        if (!firstFrame) {
            val big = maxHeight > 220.dp
            Box(
                modifier = Modifier
                    .matchParentSize()
                    .background(
                        Brush.verticalGradient(listOf(Color(0xFF0B1A3A), Color(0xFF050814)))
                    ),
                contentAlignment = Alignment.Center
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(
                        text = "MIROVOY",
                        color = Color.White,
                        fontSize = if (big) 34.sp else 18.sp,
                        fontWeight = FontWeight.Black,
                        letterSpacing = if (big) 6.sp else 3.sp
                    )
                    Text(
                        text = "TV",
                        color = Color(0xFF38BDF8),
                        fontSize = if (big) 22.sp else 13.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = if (big) 12.sp else 6.sp
                    )
                    Spacer(Modifier.height(if (big) 16.dp else 8.dp))
                    if (buffering) {
                        CircularProgressIndicator(
                            color = Color(0xFF38BDF8),
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(if (big) 28.dp else 18.dp)
                        )
                    }
                }
            }
        }
    }
}
