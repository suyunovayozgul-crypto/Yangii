package uz.oktv.iptv

import android.annotation.SuppressLint
import android.content.Context
import android.provider.Settings
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.UUID

/**
 * Yagona sozlama joyi. Boshqa hech qayerda domen yoki playlist manzili yozilmaydi:
 * playlist / kino / EPG manzillarini server beradi (MirovoySession.liveUrl va h.k.).
 */
object MirovoyConfig {
    const val API_BASE = "https://mirovoytv.uz"
    const val BOT_URL = "https://t.me/vipipturl_bot"

    /** Internet yo'q bo'lsa, oxirgi muvaffaqiyatli yangilanishdan keyin shuncha vaqt ishlayveradi. */
    const val GRACE_MS = 3L * 24L * 3600L * 1000L

    /** Kirish tokeni tugashiga shuncha qolganda yangilanadi. */
    const val REFRESH_BEFORE_MS = 2L * 3600L * 1000L
}

data class MirovoySession(
    val accessToken: String,
    val accessExpiresAtMs: Long,
    val deviceCode: String,
    val tariff: String,
    val tariffExpiresAtMs: Long,
    val liveUrl: String,
    val vodUrl: String,
    val epgUrl: String
)

/** Server aniq rad etgan holatlar: expired, blocked, rate_limited, unauthorized ... */
class MirovoyAuthException(
    val code: String,
    val httpCode: Int,
    val deviceCode: String = ""
) : Exception(code)

object MirovoyAuth {

    private const val PREFS = "mirovoy_auth"
    private const val BROKEN_ANDROID_ID = "9774d56d682e549c"

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Kinopoisk API kaliti — serverdan keladi (ilova ichida saqlanmaydi). */
    fun kpKey(context: Context): String =
        prefs(context).getString("kp_key", "") ?: ""

    fun deviceCode(context: Context): String =
        prefs(context).getString("device_code", "") ?: ""

    /** Diskdagi oxirgi sessiya (tarmoqsiz). Yo'q bo'lsa null. */
    fun cached(context: Context): MirovoySession? {
        val p = prefs(context)
        val access = p.getString("access_token", null) ?: return null
        return MirovoySession(
            accessToken = access,
            accessExpiresAtMs = p.getLong("access_exp_ms", 0L),
            deviceCode = p.getString("device_code", "") ?: "",
            tariff = p.getString("tariff", "") ?: "",
            tariffExpiresAtMs = p.getLong("tariff_exp_ms", 0L),
            liveUrl = p.getString("url_live", "") ?: "",
            vodUrl = p.getString("url_vod", "") ?: "",
            epgUrl = p.getString("url_epg", "") ?: ""
        )
    }

    /**
     * Sessiyani tayyorlaydi (bloklaydi — IO oqimida chaqiring).
     *  - force=false: kirish tokeni hali yangi bo'lsa, tarmoqqa chiqmaydi.
     *  - Tarmoq/server (5xx) ishlamasa: oxirgi muvaffaqiyatdan 3 kun ichida keshdagi sessiya qaytadi.
     *  - Server aniq rad etsa (masalan 429) MirovoyAuthException tashlaydi.
     *  - Hech narsa yo'q va tarmoq yo'q bo'lsa null qaytaradi.
     */
    fun ensure(context: Context, force: Boolean = false): MirovoySession? {
        val p = prefs(context)
        val cached = cached(context)
        val now = System.currentTimeMillis()

        if (!force && cached != null &&
            cached.accessExpiresAtMs - now > MirovoyConfig.REFRESH_BEFORE_MS
        ) return cached

        return try {
            val deviceToken = p.getString("device_token", null)
            val json = if (deviceToken != null) {
                try {
                    refresh(deviceToken)
                } catch (e: MirovoyAuthException) {
                    if (e.httpCode == 401) register(context) else throw e
                }
            } else {
                register(context)
            }
            save(context, json)
        } catch (e: MirovoyAuthException) {
            if (e.httpCode >= 500) offlineFallback(p, cached, now) else throw e
        } catch (e: Exception) {
            offlineFallback(p, cached, now)
        }
    }

    private fun offlineFallback(
        p: android.content.SharedPreferences,
        cached: MirovoySession?,
        now: Long
    ): MirovoySession? {
        val lastOk = p.getLong("last_ok_ms", 0L)
        return if (cached != null && now - lastOk in 0..MirovoyConfig.GRACE_MS) cached else null
    }

    // --- tarmoq -----------------------------------------------------------

    private fun register(context: Context): JSONObject {
        val body = JSONObject()
            .put("device_id", deviceId(context))
            .put("platform", "android")
            .put("app_version", APP_VERSION_NAME)
        return postJson("/api/v1/register", body)
    }

    private fun refresh(deviceToken: String): JSONObject =
        postJson("/api/v1/refresh", JSONObject().put("device_token", deviceToken))

    private fun postJson(path: String, body: JSONObject): JSONObject {
        val conn = URL(MirovoyConfig.API_BASE + path).openConnection() as HttpURLConnection
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 8000
            conn.readTimeout = 12000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }

            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader()?.use { it.readText() } ?: ""

            if (code !in 200..299) {
                val err = try {
                    JSONObject(text).optString("error", "http_$code")
                } catch (_: Exception) {
                    "http_$code"
                }
                throw MirovoyAuthException(err, code)
            }
            return JSONObject(text)
        } finally {
            conn.disconnect()
        }
    }

    private fun save(context: Context, j: JSONObject): MirovoySession {
        // Eski boxlarda soat noto'g'ri bo'lishi mumkin: server vaqtiga nisbatan tuzatamiz.
        val offset = j.getLong("server_time") * 1000L - System.currentTimeMillis()
        val urls = j.getJSONObject("urls")

        val e = prefs(context).edit()
        if (j.has("device_token")) e.putString("device_token", j.getString("device_token"))
        e.putString("access_token", j.getString("access_token"))
            .putLong("access_exp_ms", j.getLong("access_expires_at") * 1000L - offset)
            .putString("device_code", j.optString("device_code", ""))
            .putString("tariff", j.optString("tariff", ""))
            .putLong("tariff_exp_ms", j.optLong("tariff_expires_at", 0L) * 1000L - offset)
            .putString("url_live", urls.optString("live", ""))
            .putString("url_vod", urls.optString("vod", ""))
            .putString("url_epg", urls.optString("epg", ""))
            .putString("kp_key", j.optString("kp_key", ""))
            .putLong("last_ok_ms", System.currentTimeMillis())
            .apply()
        return cached(context)!!
    }

    @SuppressLint("HardwareIds")
    private fun deviceId(context: Context): String {
        val p = prefs(context)
        val androidId = Settings.Secure.getString(
            context.contentResolver, Settings.Secure.ANDROID_ID
        ) ?: ""
        val fallback = p.getString("fallback_id", null)
            ?: UUID.randomUUID().toString().also { p.edit().putString("fallback_id", it).apply() }

        // Ba'zi arzon boxlarda hammasida bir xil ANDROID_ID bo'ladi — unda tasodifiy ID ishlatamiz.
        val raw = if (androidId.length >= 8 && androidId != BROKEN_ANDROID_ID) androidId else fallback
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("mirovoy:$raw".toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    /** Foydalanuvchiga ko'rsatiladigan xabar. */
    fun errorText(e: MirovoyAuthException): String = when (e.code) {
        "expired" -> "Sinov muddati tugadi. Obuna olish uchun ${MirovoyConfig.BOT_URL} ga " +
            "quyidagi kodni yuboring: ${e.deviceCode}"
        "blocked" -> "Qurilma bloklangan. Kod: ${e.deviceCode}. Aloqa: ${MirovoyConfig.BOT_URL}"
        "rate_limited" -> "Juda ko'p urinish. Birozdan keyin qayta urinib ko'ring."
        else -> "Server xatosi (${e.code}). Birozdan keyin qayta urinib ko'ring."
    }
}
