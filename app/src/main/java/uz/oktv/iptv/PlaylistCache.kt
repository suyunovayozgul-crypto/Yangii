package uz.oktv.iptv

import android.content.Context
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap

/**
 * Diskdagi haqiqiy kesh: playlist matni filesDir/playlist_cache/<key>.m3u da turadi.
 *  - readCached(): tarmoqsiz, darrov (ilova ochilishi shu bilan tez bo'ladi)
 *  - refresh():   ETag bilan so'raydi; o'zgarmagan bo'lsa 304 (null), yangilangan bo'lsa yangi natija.
 *                 Yangi fayl avval vaqtincha faylga yoziladi va faqat to'g'ri chiqsa keshni almashtiradi.
 */
object PlaylistCache {

    const val KEY_LIVE = "mirovoy_live"
    const val KEY_VOD = "mirovoy_vod"

    private val locks = ConcurrentHashMap<String, Any>()

    private fun counts(context: Context) =
        context.applicationContext.getSharedPreferences("playlist_counts", Context.MODE_PRIVATE)

    /** Keshdagi yozuvlar soni (bosh sahifada ko'rsatish uchun; tahlil qilmasdan). */
    fun cachedCount(context: Context, key: String): Int = counts(context).getInt(key, 0)

    private fun dir(context: Context): File =
        File(context.applicationContext.filesDir, "playlist_cache").apply { mkdirs() }

    private fun dataFile(context: Context, key: String) = File(dir(context), "$key.m3u")
    private fun etagFile(context: Context, key: String) = File(dir(context), "$key.etag")

    /** Foydalanuvchi playlisti uchun kalit (URL o'zgarsa, kesh ham yangilanadi). */
    fun userKey(p: PersonalPlaylist): String = "user_${p.id}_${p.url.hashCode().toUInt()}"

    fun readCached(context: Context, key: String): PersonalPlaylistLoadResult? {
        val f = dataFile(context, key)
        if (!f.exists() || f.length() == 0L) return null
        return try {
            f.bufferedReader().use { PersonalPlaylistLoader.parse(it) }
                .takeIf { it.channels.isNotEmpty() }
                ?.also { counts(context).edit().putInt(key, it.channels.size).apply() }
        } catch (_: Exception) {
            null
        }
    }

    fun clear(context: Context, key: String) {
        synchronized(locks.getOrPut(key) { Any() }) {
            dataFile(context, key).delete()
            etagFile(context, key).delete()
            counts(context).edit().remove(key).apply()
        }
    }

    /**
     * Tarmoqdan yangilaydi (bloklaydi — IO oqimida chaqiring).
     * @return yangi natija; keshdagi bilan bir xil bo'lsa (304) null.
     * @throws MirovoyAuthException server 401/403 qaytarsa
     */
    fun refresh(context: Context, key: String, url: String, bearer: String?): PersonalPlaylistLoadResult? {
        return synchronized(locks.getOrPut(key) { Any() }) {
            val data = dataFile(context, key)
            val etagF = etagFile(context, key)
            val etag = if (data.exists() && etagF.exists()) etagF.readText().trim() else ""

            val conn = URL(url.trim()).openConnection() as HttpURLConnection
            try {
                conn.connectTimeout = 10000
                conn.readTimeout = 25000
                conn.instanceFollowRedirects = true
                if (!bearer.isNullOrEmpty()) conn.setRequestProperty("Authorization", "Bearer $bearer")
                if (etag.isNotEmpty()) conn.setRequestProperty("If-None-Match", etag)

                val code = conn.responseCode
                if (code == HttpURLConnection.HTTP_NOT_MODIFIED) return@synchronized null
                if (code == 401 || code == 403) {
                    val text = conn.errorStream?.bufferedReader()?.use { it.readText() } ?: ""
                    val j = try { org.json.JSONObject(text) } catch (_: Exception) { org.json.JSONObject() }
                    throw MirovoyAuthException(
                        j.optString("error", "http_$code"), code, j.optString("device_code", "")
                    )
                }
                if (code !in 200..299) throw IllegalStateException("HTTP $code")

                val tmp = File(dir(context), "$key.tmp")
                conn.inputStream.use { input -> tmp.outputStream().use { input.copyTo(it) } }

                val result = tmp.bufferedReader().use { PersonalPlaylistLoader.parse(it) }
                if (result.channels.isEmpty()) {
                    tmp.delete()
                    throw IllegalStateException("Playlist bo'sh — eski kesh saqlanadi")
                }

                data.delete()
                if (!tmp.renameTo(data)) {
                    tmp.copyTo(data, overwrite = true)
                    tmp.delete()
                }
                counts(context).edit().putInt(key, result.channels.size).apply()
                val newEtag = conn.getHeaderField("ETag")
                if (newEtag.isNullOrEmpty()) etagF.delete() else etagF.writeText(newEtag)
                result
            } finally {
                conn.disconnect()
            }
        }
    }

    /**
     * Foydalanuvchining o'z playlisti uchun: kesh bo'lsa darrov qaytaradi va fonda yangilaydi
     * (yangilanish keyingi ochilishda ko'rinadi); kesh bo'lmasa yuklab qaytaradi.
     */
    fun loadCacheFirst(context: Context, key: String, url: String): PersonalPlaylistLoadResult {
        val cached = readCached(context, key)
        if (cached != null) {
            val app = context.applicationContext
            Thread { try { refresh(app, key, url, null) } catch (_: Exception) { } }.start()
            return cached
        }
        return refresh(context, key, url, null)
            ?: throw IllegalStateException("Bo'sh javob")
    }
}
