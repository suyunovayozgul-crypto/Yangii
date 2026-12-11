package uz.oktv.iptv

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import androidx.compose.ui.res.painterResource
import androidx.compose.foundation.Image
import uz.oktv.iptv.model.AppLang
import uz.oktv.iptv.utils.Strings

// Ranglar
private val BgDark       = Color(0xFF0A1628)
private val CardDark     = Color(0xFF0D1F35)
private val CardSelected = Color(0xFF0D1F35)
private val AccentPink   = Color(0xFFE91E63)
private val AccentBlue   = Color(0xFF1E88E5)
private val TextWhite    = Color.White
private val TextGray     = Color(0xFF8899AA)
private val LiveGreen    = Color(0xFF4CAF50)
private val LiveRed      = Color(0xFFE53935)

@Composable
fun HomeScreen(
    channels: List<M3UChannel> = emptyList(),
    vodCount: Int = 0,
    onPackages: () -> Unit = {},
    epgMap: Map<String, List<EpgProgram>> = emptyMap(),
    lang: AppLang = AppLang.RU,
    onLiveTv: () -> Unit,
    onMovies: () -> Unit,
    onSport: () -> Unit,
    onSeries: () -> Unit,
    onPlaylist: () -> Unit,
    onSettings: () -> Unit,
    onRefresh: () -> Unit,
    onExit: () -> Unit
) {
    val context = LocalContext.current
    val nowMs = System.currentTimeMillis()
    fun s(key: String) = Strings.get(key, lang)

    val sportKeywords = remember { listOf(
        "real madrid","barcelona","atletico","manchester city","manchester united",
        "liverpool","chelsea","arsenal","tottenham","bayern","borussia","dortmund",
        "juventus","milan","inter","napoli","roma","psg",
        "cska","зенит","zenit","spartak","спартак","lokomotiv","локомотив","dynamo","динамо",
        "pakhtakor","пахтакор","bunyodkor","бунёдкор","nasaf","neftchi",
        "сборная","national team",
        "лига чемпионов","champions league","europa league","premier league",
        "la liga","serie a","bundesliga","world cup","чемпионат мира",
        "финал","final","полуфинал","semifinal","кубок","cup",
        "ufc","mma","бокс","boxing","formula 1","гран-при","nba","nhl",
        "хоккей","баскетбол","волейбол","теннис","wimbledon",
        "матч","match","турнир","лига","league","чемпионат"
    ) }

    val sportChKw = remember { listOf(
        "матч","sport","eurosport","setanta","футбол","nba","ufc","formula","бокс","arena","bein"
    ) }

    val kinoChKw = remember { listOf(
        "кино","cinema","movie","film","premier","tv1000","наше кино","мегахит","amedia"
    ) }

    // Hozir va keyingi 7 kun ichida bo'ladigan sport o'yinlari
    val sportItems = remember(epgMap, channels) {
        val weekMs = 7L * 24L * 3600L * 1000L
        channels.filter { ch ->
            sportChKw.any { ch.name.lowercase().contains(it) } ||
            ch.group.lowercase().contains("спорт") || ch.group.lowercase().contains("sport")
        }.flatMap { ch ->
            val progs = epgMap[ch.tvgId] ?: epgMap[ch.name] ?: emptyList()
            progs.filter { p ->
                val isNow  = p.startTimeMs <= nowMs && p.stopTimeMs >= nowMs
                val isFuture = p.startTimeMs > nowMs && (p.startTimeMs - nowMs) < weekMs
                (isNow || isFuture) && sportKeywords.any { k -> p.title.lowercase().contains(k) }
            }.map { prog ->
                Triple(ch, prog, prog.startTimeMs <= nowMs && prog.stopTimeMs >= nowMs)
            }
        }.sortedWith(compareByDescending<Triple<M3UChannel, EpgProgram, Boolean>> { it.third }
            .thenBy { it.second.startTimeMs })
        .distinctBy { it.second.title + it.second.startTimeMs }
        .take(15)
    }

    val movieItems = remember(epgMap, channels) {
        channels.filter { ch ->
            kinoChKw.any { ch.name.lowercase().contains(it) } ||
            ch.group.lowercase().contains("кино") || ch.group.lowercase().contains("фильм")
        }.mapNotNull { ch ->
            val prog = (epgMap[ch.tvgId] ?: epgMap[ch.name])?.firstOrNull { p ->
                p.startTimeMs <= nowMs && p.stopTimeMs >= nowMs
            }
            if (prog != null) Pair(ch, prog) else null
        }.take(10)
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(BgDark)
    ) {
        // Fon rasmi — yarim shaffof
        Image(
            painter = painterResource(id = R.drawable.home_bg),
            contentDescription = null,
            modifier = Modifier.fillMaxSize(),
            contentScale = ContentScale.Crop,
            alpha = 0.15f
        )

        // Fon ustida qoramtir gradient
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(
                    androidx.compose.ui.graphics.Brush.verticalGradient(
                        listOf(
                            Color(0xCC0A1628),
                            Color(0xDD0A1628),
                            Color(0xEE0A1628)
                        )
                    )
                )
        )

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(0.dp)
        ) {

            // ── HEADER: MIROVOY + IPTV PLAYER ────────────────────────
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.Bottom
            ) {
                Column {
                    Text(
                        text = "MIROVOY",
                        color = TextWhite,
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Black,
                        letterSpacing = 2.sp
                    )
                    Text(
                        text = s("home_iptv_player"),
                        color = AccentBlue,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 3.sp
                    )
                }
                Text(
                    text = APP_VERSION_NAME,
                    color = TextGray,
                    fontSize = 12.sp
                )
            }

            Spacer(Modifier.height(24.dp))

            // ── ASOSIY 2 BO'LIM: Online TV + Kinolar ─────────────────
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                BigCard(
                    icon = Icons.Filled.LiveTv,
                    title = "Mirovoy Online TV",
                    subtitle = "${channels.size} ${s("home_channels")}",
                    accent = AccentPink,
                    modifier = Modifier.weight(1f).height(180.dp),
                    onClick = onLiveTv
                )
                BigCard(
                    icon = Icons.Filled.Movie,
                    title = "Mirovoy Kinolar",
                    subtitle = if (vodCount > 0) {
                        "$vodCount " + (if (lang == AppLang.RU) "фильмов" else "ta film")
                    } else {
                        if (lang == AppLang.RU) "Скоро" else "Tez orada"
                    },
                    accent = AccentBlue,
                    modifier = Modifier.weight(1f).height(180.dp),
                    onClick = onMovies
                )
            }

            Spacer(Modifier.height(12.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                SmallCard(Icons.Filled.SportsSoccer, "Sport", Modifier.weight(1f).height(84.dp), onSport)
                SmallCard(Icons.Filled.SwapHoriz, if (lang == AppLang.RU) "Плейлисты" else "Ro'yxatlar", Modifier.weight(1f).height(84.dp), onPlaylist)
            }

            Spacer(Modifier.height(12.dp))
            PackagesCard(onClick = onPackages, lang = lang)

            // ── TARIF / KOD / OBUNA ───────────────────────────────────
            val accessSession = remember(channels.size, vodCount) { MirovoyAuth.cached(context) }
            if (accessSession != null) {
                Spacer(Modifier.height(12.dp))
                AccessCard(accessSession, lang)
            }

            Spacer(Modifier.height(20.dp))

            // ── QUYI 3 TUGMA ──────────────────────────────────────────
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                BottomBtn(Icons.Filled.Settings,  s("home_settings"), Modifier.weight(1f), onSettings)
                BottomBtn(Icons.Filled.Refresh,   s("home_refresh"),  Modifier.weight(1f), onRefresh)
                BottomBtn(Icons.Filled.ExitToApp, s("home_exit"),     Modifier.weight(1f), onExit)
            }

            // ── SPORT E'LONLARI ───────────────────────────────────────
            if (sportItems.isNotEmpty()) {
                Spacer(Modifier.height(20.dp))
                Text(s("home_now_sport"), color = TextWhite, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    sportItems.forEach { (ch, prog, isNow) ->
                        SportCard(ch, prog, isNow, s("home_live_badge"), onSport)
                    }
                }
            }

            // ── KINO E'LONLARI ────────────────────────────────────────
            if (movieItems.isNotEmpty()) {
                Spacer(Modifier.height(16.dp))
                Text(s("home_now_movies"), color = TextWhite, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    movieItems.forEach { (ch, prog) ->
                        SportCard(ch, prog, true, s("home_live_badge"), onMovies)
                    }
                }
            }

            // Keyingi o'yinlar — faqat kelajakdagilar
            val nextSportItems = sportItems.filter { (_, _, isNow) -> !isNow }
            if (nextSportItems.isNotEmpty()) {
                Spacer(Modifier.height(16.dp))
                Text(s("home_next_sport"), color = TextWhite, fontSize = 13.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(8.dp))
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    nextSportItems.forEach { (ch, prog, _) ->
                        SportCard(ch, prog, false, s("home_live_badge"), onSport)
                    }
                }
            }

            Spacer(Modifier.height(16.dp))
        }
    }
}

@Composable
private fun SmallCard(icon: ImageVector, label: String?, modifier: Modifier, onClick: () -> Unit) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(14.dp))
            .background(CardDark)
            .clickable { onClick() },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Icon(imageVector = icon, contentDescription = label, tint = TextGray, modifier = Modifier.size(28.dp))
        if (label != null) {
            Spacer(Modifier.height(6.dp))
            Text(label, color = TextGray, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun BigCard(
    icon: ImageVector, title: String, subtitle: String, accent: Color,
    modifier: Modifier, onClick: () -> Unit
) {
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(18.dp))
            .background(
                androidx.compose.ui.graphics.Brush.linearGradient(
                    listOf(accent.copy(alpha = 0.30f), CardDark, CardDark)
                )
            )
            .border(1.5.dp, accent.copy(alpha = 0.9f), RoundedCornerShape(18.dp))
            .clickable { onClick() }
            .padding(16.dp)
    ) {
        Column(
            modifier = Modifier.fillMaxSize(),
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            Box(
                modifier = Modifier.size(52.dp).clip(RoundedCornerShape(14.dp)).background(accent),
                contentAlignment = Alignment.Center
            ) {
                Icon(icon, null, tint = TextWhite, modifier = Modifier.size(26.dp))
            }
            Column {
                Text(title, color = TextWhite, fontSize = 17.sp, fontWeight = FontWeight.Black)
                Spacer(Modifier.height(2.dp))
                Text(subtitle, color = TextGray, fontSize = 12.sp)
            }
        }
    }
}

@Composable
private fun PackagesCard(onClick: () -> Unit, lang: AppLang) {
    val gold = Color(0xFFF59E0B)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(
                androidx.compose.ui.graphics.Brush.linearGradient(
                    listOf(gold.copy(alpha = 0.22f), CardDark, CardDark)
                )
            )
            .border(1.5.dp, gold.copy(alpha = 0.85f), RoundedCornerShape(16.dp))
            .clickable { onClick() }
            .padding(14.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier.size(46.dp).clip(RoundedCornerShape(12.dp)).background(gold),
            contentAlignment = Alignment.Center
        ) {
            Icon(Icons.Filled.ShoppingCart, null, tint = Color.Black, modifier = Modifier.size(24.dp))
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                if (lang == AppLang.RU) "Платные пакеты" else "Pullik paketlar",
                color = TextWhite, fontSize = 16.sp, fontWeight = FontWeight.Black
            )
            Text(
                if (lang == AppLang.RU) "Премиум плейлисты · цены · тест" else "Premium playlistlar · narxlar · test",
                color = TextGray, fontSize = 12.sp
            )
        }
        Text("›", color = gold, fontSize = 26.sp, fontWeight = FontWeight.Bold)
    }
}

/** Tarif holati, qurilma kodi va obuna olish (bot) — token olish shu yerdan. */
@Composable
private fun AccessCard(session: MirovoySession, lang: AppLang) {
    val context = LocalContext.current
    val ru = lang == AppLang.RU
    val now = System.currentTimeMillis()
    val days = if (session.tariffExpiresAtMs > now) ((session.tariffExpiresAtMs - now) / 86_400_000L).toInt() + 1 else 0

    val status = when (session.tariff) {
        "paid" -> if (ru) "Подписка активна: $days дн." else "Obuna faol: $days kun"
        "trial" -> if (ru) "Пробный период: $days дн." else "Sinov muddati: $days kun"
        "expired" -> if (ru) "Срок истёк" else "Muddat tugagan"
        "blocked" -> if (ru) "Устройство заблокировано" else "Qurilma bloklangan"
        else -> if (ru) "Подключение..." else "Ulanmoqda..."
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(CardDark)
            .border(1.dp, Color(0xFF1E3A5F), RoundedCornerShape(14.dp))
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Text(status, color = TextWhite, fontSize = 14.sp, fontWeight = FontWeight.Bold)
        if (session.deviceCode.isNotEmpty()) {
            Text(
                (if (ru) "Код устройства: " else "Qurilma kodi: ") + session.deviceCode,
                color = AccentBlue, fontSize = 13.sp, fontWeight = FontWeight.Bold
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(
                modifier = Modifier
                    .weight(1f).height(40.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color(0xFF16304F))
                    .clickable {
                        try {
                            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                            cm.setPrimaryClip(android.content.ClipData.newPlainText("code", session.deviceCode))
                            android.widget.Toast.makeText(
                                context, if (ru) "Код скопирован" else "Kod nusxalandi",
                                android.widget.Toast.LENGTH_SHORT
                            ).show()
                        } catch (_: Exception) { }
                    },
                contentAlignment = Alignment.Center
            ) {
                Text(if (ru) "Копировать код" else "Kodni nusxalash", color = TextWhite, fontSize = 12.sp)
            }
            Box(
                modifier = Modifier
                    .weight(1f).height(40.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(AccentBlue)
                    .clickable {
                        try {
                            context.startActivity(
                                android.content.Intent(
                                    android.content.Intent.ACTION_VIEW,
                                    android.net.Uri.parse(MirovoyConfig.BOT_URL)
                                )
                            )
                        } catch (_: Exception) { }
                    },
                contentAlignment = Alignment.Center
            ) {
                Text(if (ru) "Получить подписку" else "Obuna olish", color = TextWhite, fontSize = 12.sp, fontWeight = FontWeight.Bold)
            }
        }
    }
}

@Composable
private fun BottomBtn(icon: ImageVector, label: String, modifier: Modifier, onClick: () -> Unit) {
    Column(
        modifier = modifier
            .height(64.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(CardDark)
            .clickable { onClick() },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Icon(imageVector = icon, contentDescription = label, tint = AccentBlue, modifier = Modifier.size(22.dp))
        Spacer(Modifier.height(4.dp))
        Text(label, color = TextGray, fontSize = 10.sp)
    }
}

@Composable
private fun SportCard(
    channel: M3UChannel, prog: EpgProgram,
    isNow: Boolean, liveBadge: String, onClick: () -> Unit
) {
    Column(
        modifier = Modifier
            .width(150.dp)
            .clip(RoundedCornerShape(12.dp))
            .background(CardDark)
            .border(1.dp, if (isNow) LiveGreen else Color(0xFF1E3A5F), RoundedCornerShape(12.dp))
            .clickable { onClick() }
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (channel.logo.isNotEmpty()) {
                AsyncImage(
                    model = channel.logo,
                    contentDescription = channel.name,
                    modifier = Modifier.size(28.dp).clip(RoundedCornerShape(4.dp)),
                    contentScale = ContentScale.Fit
                )
            } else {
                Box(
                    modifier = Modifier.size(28.dp).clip(RoundedCornerShape(4.dp)).background(AccentPink),
                    contentAlignment = Alignment.Center
                ) {
                    Text(channel.name.take(2).uppercase(), color = TextWhite, fontSize = 8.sp, fontWeight = FontWeight.Bold)
                }
            }
            Box(
                modifier = Modifier.size(8.dp).clip(CircleShape)
                    .background(if (isNow) LiveGreen else LiveRed)
            )
        }
        Text(prog.title, color = TextWhite, fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(channel.name, color = AccentBlue, fontSize = 9.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(
            if (isNow) liveBadge else "🕐 ${prog.startTimeStr}",
            color = if (isNow) LiveGreen else TextGray,
            fontSize = 9.sp, fontWeight = FontWeight.Bold
        )
    }
}
