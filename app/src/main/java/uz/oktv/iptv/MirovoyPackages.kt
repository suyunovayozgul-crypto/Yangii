package uz.oktv.iptv

import android.content.Context
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

data class PackageItem(
    val id: Int,
    val title: String,
    val price: String,
    val description: String,
    val count: Int
)

data class PackagesData(
    val packages: List<PackageItem>,
    /** telegram / whatsapp / instagram / youtube / phone / site -> tayyor havola */
    val contacts: Map<String, String>
)

/** Pullik paketlar: ro'yxat, narxlar, aloqa havolalari va test playlistlari serverdan keladi. */
object MirovoyPackages {

    private const val PREFS = "mirovoy_packages"

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun parse(text: String): PackagesData {
        val j = JSONObject(text)
        val items = ArrayList<PackageItem>()
        val arr = j.optJSONArray("packages")
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                items.add(
                    PackageItem(
                        id = o.getInt("id"),
                        title = o.optString("title", ""),
                        price = o.optString("price", ""),
                        description = o.optString("description", ""),
                        count = o.optInt("count", 0)
                    )
                )
            }
        }
        val contacts = LinkedHashMap<String, String>()
        val c = j.optJSONObject("contacts")
        if (c != null) {
            for (k in c.keys()) contacts[k] = c.optString(k, "")
        }
        return PackagesData(items, contacts)
    }

    fun cached(context: Context): PackagesData? {
        val text = prefs(context).getString("json", null) ?: return null
        return try { parse(text) } catch (_: Exception) { null }
    }

    /** Bloklaydi (IO oqimida chaqiring). Tarmoq bo'lmasa keshdagi nusxani qaytaradi. */
    fun load(context: Context): PackagesData? {
        return try {
            val session = MirovoyAuth.ensure(context) ?: return cached(context)
            val conn = URL(MirovoyConfig.API_BASE + "/api/v1/packages").openConnection() as HttpURLConnection
            try {
                conn.connectTimeout = 8000
                conn.readTimeout = 12000
                conn.setRequestProperty("Authorization", "Bearer ${session.accessToken}")
                if (conn.responseCode !in 200..299) return cached(context)
                val text = conn.inputStream.bufferedReader().use { it.readText() }
                val data = parse(text)
                prefs(context).edit().putString("json", text).apply()
                data
            } finally {
                conn.disconnect()
            }
        } catch (_: Exception) {
            cached(context)
        }
    }

    /** Paketning test playlisti: kesh bo'lsa shu, bo'lmasa yuklaydi. */
    fun loadPlaylist(context: Context, id: Int): PersonalPlaylistLoadResult {
        val key = "pkg_$id"
        val cached = PlaylistCache.readCached(context, key)
        val session = try { MirovoyAuth.ensure(context) } catch (_: Exception) { null }
        if (session == null) {
            return cached ?: throw IllegalStateException("Internet yo'q")
        }
        return try {
            PlaylistCache.refresh(
                context, key, "${MirovoyConfig.API_BASE}/api/v1/packages/$id.m3u8", session.accessToken
            ) ?: cached ?: throw IllegalStateException("Playlist bo'sh")
        } catch (e: Exception) {
            cached ?: throw e
        }
    }
}
