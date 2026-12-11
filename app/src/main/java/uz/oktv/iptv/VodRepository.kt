package uz.oktv.iptv

import android.content.Context

data class VodPlaylistResult(
    val channels: List<M3UChannel>,
    val categories: Set<String>
)

private const val VOD_ID_BASE = 100000

/** "Mirovoy TV: Hind kino" -> "Hind kino" (ko'rsatish uchun; filtr asl nom bilan ishlaydi). */
fun cleanVodGroup(group: String?): String {
    val g = group?.trim().orEmpty()
    val cleaned = g.replace(Regex("^\\s*Mirovoy\\s*TV\\s*[:\\-–]?\\s*", RegexOption.IGNORE_CASE), "").trim()
    return cleaned.ifBlank { g }
}

private fun toVodResult(r: PersonalPlaylistLoadResult): VodPlaylistResult {
    val hidden = setOf("Все", "❤️ Избранное")
    return VodPlaylistResult(
        channels = r.channels.map { it.copy(id = VOD_ID_BASE + it.id) },
        categories = r.categories.filter { it !in hidden }.toSet()
    )
}

/**
 * Kino ro'yxati. Manzilni server beradi (MirovoyAuth), qattiq yozilgan URL yo'q.
 * Kesh bo'lsa darrov qaytadi, yangilanish fonda; kesh bo'lmasa yuklab qaytaradi.
 * Xatolikda bo'sh natija qaytaradi (ilova yiqilmaydi).
 */
fun fetchVodPlaylistCached(context: Context): VodPlaylistResult {
    val app = context.applicationContext
    return try {
        val cached = PlaylistCache.readCached(app, PlaylistCache.KEY_VOD)
        if (cached != null) {
            Thread {
                try {
                    val s = MirovoyAuth.ensure(app)
                    if (s != null && s.vodUrl.isNotEmpty()) {
                        PlaylistCache.refresh(app, PlaylistCache.KEY_VOD, s.vodUrl, s.accessToken)
                    }
                } catch (_: Exception) {
                }
            }.start()
            return toVodResult(cached)
        }

        val session = MirovoyAuth.ensure(app)
        if (session == null || session.vodUrl.isEmpty()) {
            VodPlaylistResult(emptyList(), emptySet())
        } else {
            val fresh = PlaylistCache.refresh(app, PlaylistCache.KEY_VOD, session.vodUrl, session.accessToken)
                ?: PlaylistCache.readCached(app, PlaylistCache.KEY_VOD)
            if (fresh == null) VodPlaylistResult(emptyList(), emptySet()) else toVodResult(fresh)
        }
    } catch (e: MirovoyAuthException) {
        // Muddat tugagan / bloklangan: eski keshni ham ko'rsatmaymiz.
        if (e.code == "expired" || e.code == "blocked") PlaylistCache.clear(app, PlaylistCache.KEY_VOD)
        VodPlaylistResult(emptyList(), emptySet())
    } catch (e: Exception) {
        e.printStackTrace()
        VodPlaylistResult(emptyList(), emptySet())
    }
}
