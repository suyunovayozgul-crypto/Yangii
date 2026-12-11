package uz.oktv.iptv

import android.content.Intent
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val PkgBg = Color(0xFF070B14)
private val PkgCard = Color(0xFF0D1426)
private val PkgGold = Color(0xFFF59E0B)
private val PkgBlue = Color(0xFF2563EB)
private val PkgGray = Color(0xFF94A3B8)

private val CONTACT_ORDER = listOf("telegram", "whatsapp", "phone", "instagram", "youtube", "site")
private val CONTACT_LABEL = mapOf(
    "telegram" to "Telegram",
    "whatsapp" to "WhatsApp",
    "phone" to "Qo'ng'iroq",
    "instagram" to "Instagram",
    "youtube" to "YouTube",
    "site" to "Sayt"
)

private fun openLink(context: android.content.Context, url: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
    } catch (_: Exception) {
        Toast.makeText(context, "Ochib bo'lmadi", Toast.LENGTH_SHORT).show()
    }
}

/** Pullik paketlar: nomi, narxi, tavsifi, test ko'rish va sotib olish (aloqa) tugmalari. */
@Composable
fun PackagesScreen(
    onBack: () -> Unit,
    onOpenPlaylist: (String, PersonalPlaylistLoadResult) -> Unit
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var data by remember { mutableStateOf(MirovoyPackages.cached(context)) }
    var loading by remember { mutableStateOf(data == null) }
    var openingId by remember { mutableStateOf<Int?>(null) }
    var expandedId by remember { mutableStateOf<Int?>(null) }

    BackHandler { onBack() }

    LaunchedEffect(Unit) {
        val fresh = withContext(Dispatchers.IO) { MirovoyPackages.load(context) }
        if (fresh != null) data = fresh
        loading = false
    }

    val d = data

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(PkgBg)
            .padding(horizontal = 16.dp, vertical = 14.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(
                modifier = Modifier
                    .size(42.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(Color(0xFF111A2E))
                    .clickable { onBack() },
                contentAlignment = Alignment.Center
            ) {
                Text("←", color = Color.White, fontSize = 20.sp)
            }
            Spacer(Modifier.width(12.dp))
            Column {
                Text("Pullik paketlar", color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Black)
                Text("Premium playlistlar", color = PkgGray, fontSize = 12.sp)
            }
        }

        Spacer(Modifier.height(14.dp))

        if (d == null || d.packages.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                if (loading) {
                    CircularProgressIndicator(color = PkgBlue, modifier = Modifier.size(34.dp))
                } else {
                    Text(
                        "Hozircha paketlar qo'shilmagan.",
                        color = PkgGray, fontSize = 14.sp
                    )
                }
            }
        } else {
            LazyColumn(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                item {
                    Text(
                        "Quyidagi paketlar pullik. «Ko'rish» tugmasi — kanallarni sinab ko'rish uchun test. " +
                            "Sotib olish uchun admin bilan bog'laning.",
                        color = PkgGray, fontSize = 12.sp, lineHeight = 17.sp
                    )
                }

                items(d.packages, key = { it.id }) { pkg ->
                    PackageCard(
                        pkg = pkg,
                        contacts = d.contacts,
                        opening = openingId == pkg.id,
                        expanded = expandedId == pkg.id,
                        onToggleBuy = { expandedId = if (expandedId == pkg.id) null else pkg.id },
                        onPreview = {
                            if (openingId == null) {
                                openingId = pkg.id
                                scope.launch {
                                    try {
                                        val res = withContext(Dispatchers.IO) {
                                            MirovoyPackages.loadPlaylist(context, pkg.id)
                                        }
                                        openingId = null
                                        if (res.channels.isEmpty()) {
                                            Toast.makeText(context, "Bu paketda hozircha kanal yo'q", Toast.LENGTH_SHORT).show()
                                        } else {
                                            onOpenPlaylist(pkg.title, res)
                                        }
                                    } catch (e: Exception) {
                                        openingId = null
                                        Toast.makeText(
                                            context, "Yuklab bo'lmadi: ${e.message ?: ""}", Toast.LENGTH_SHORT
                                        ).show()
                                    }
                                }
                            }
                        }
                    )
                }

                item {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Admin bilan bog'lanish", color = Color.White, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                        ContactButtons(d.contacts)
                        Spacer(Modifier.height(24.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun PackageCard(
    pkg: PackageItem,
    contacts: Map<String, String>,
    opening: Boolean,
    expanded: Boolean,
    onToggleBuy: () -> Unit,
    onPreview: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(18.dp))
            .background(PkgCard)
            .border(1.5.dp, PkgGold.copy(alpha = 0.8f), RoundedCornerShape(18.dp))
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        Text(pkg.title, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Black)

        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (pkg.price.isNotBlank()) {
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(20.dp))
                        .background(PkgGold)
                        .padding(horizontal = 12.dp, vertical = 5.dp)
                ) {
                    Text(pkg.price, color = Color.Black, fontSize = 13.sp, fontWeight = FontWeight.Black)
                }
            }
            if (pkg.count > 0) {
                Text("${pkg.count} ta kanal", color = PkgGray, fontSize = 12.sp)
            }
        }

        if (pkg.description.isNotBlank()) {
            Text(pkg.description, color = Color(0xFFCBD5E1), fontSize = 13.sp, lineHeight = 18.sp)
        }

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(44.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(PkgBlue)
                    .clickable(enabled = !opening) { onPreview() },
                contentAlignment = Alignment.Center
            ) {
                Text(
                    if (opening) "Yuklanmoqda..." else "▶  Ko'rish (test)",
                    color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.Bold
                )
            }
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(44.dp)
                    .clip(RoundedCornerShape(12.dp))
                    .background(if (expanded) Color(0xFF3A2A06) else PkgGold)
                    .border(1.dp, PkgGold, RoundedCornerShape(12.dp))
                    .clickable { onToggleBuy() },
                contentAlignment = Alignment.Center
            ) {
                Text(
                    "Sotib olish",
                    color = if (expanded) PkgGold else Color.Black,
                    fontSize = 13.sp, fontWeight = FontWeight.Black
                )
            }
        }

        if (expanded) {
            Text(
                "«${pkg.title}» paketini olish uchun admin bilan bog'laning:",
                color = PkgGray, fontSize = 12.sp
            )
            ContactButtons(contacts)
        }
    }
}

@Composable
private fun ContactButtons(contacts: Map<String, String>) {
    val context = LocalContext.current
    val keys = CONTACT_ORDER.filter { !contacts[it].isNullOrBlank() }

    if (keys.isEmpty()) {
        Text("Aloqa ma'lumotlari hozircha qo'shilmagan.", color = PkgGray, fontSize = 12.sp)
        return
    }

    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        keys.chunked(3).forEach { rowKeys ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                rowKeys.forEach { key ->
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .height(42.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(Color(0xFF16304F))
                            .clickable { openLink(context, contacts[key] ?: "") },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(CONTACT_LABEL[key] ?: key, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                    }
                }
                repeat(3 - rowKeys.size) { Spacer(Modifier.weight(1f)) }
            }
        }
    }
}
