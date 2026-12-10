package uz.oktv.iptv

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.IdentityHashMap

/**
 * Tahlil qilingan EPG ning ixcham ikkilik nusxasi.
 * XML (gz) har ochilganda qayta tahlil qilinmaydi — shu fayl bir necha soniyaning o'rniga
 * sekundning bir qismida o'qiladi. Eski boxlarda farq katta.
 * Bir xil dastur turli kalitlar (kanal nomi variantlari) ostida bitta nusxada saqlanadi.
 */
object EpgDiskIndex {

    private const val MAGIC = 0x45504732 // "EPG2"
    private const val MAX_TITLE = 300
    private const val MAX_DESC = 700

    fun file(dir: File) = File(dir, "epg_index.bin")

    /** Indeks bor va xom fayl ham bor (yangi XML tushganda indeks o'chiriladi). */
    fun isUsable(index: File, gz: File): Boolean =
        index.exists() && index.length() > 16 && gz.exists()

    fun save(index: File, map: Map<String, List<EpgProgram>>) {
        val ids = IdentityHashMap<EpgProgram, Int>()
        val programs = ArrayList<EpgProgram>()
        for (list in map.values) for (p in list) {
            if (!ids.containsKey(p)) {
                ids[p] = programs.size
                programs.add(p)
            }
        }

        val tmp = File(index.parentFile, index.name + ".tmp")
        DataOutputStream(BufferedOutputStream(FileOutputStream(tmp), 65536)).use { out ->
            out.writeInt(MAGIC)
            out.writeInt(programs.size)
            for (p in programs) {
                out.writeLong(p.startTimeMs)
                out.writeLong(p.stopTimeMs)
                out.writeUTF(p.title.take(MAX_TITLE))
                out.writeUTF(p.desc.take(MAX_DESC))
            }
            out.writeInt(map.size)
            for ((key, list) in map) {
                out.writeUTF(key.take(300))
                out.writeInt(list.size)
                for (p in list) out.writeInt(ids[p]!!)
            }
        }
        index.delete()
        if (!tmp.renameTo(index)) {
            tmp.copyTo(index, overwrite = true)
            tmp.delete()
        }
    }

    /** O'qiy olmasa (buzilgan / eski format) null qaytaradi — chaqiruvchi XML dan qayta quradi. */
    fun load(index: File): Map<String, MutableList<EpgProgram>>? {
        return try {
            DataInputStream(BufferedInputStream(FileInputStream(index), 65536)).use { inp ->
                if (inp.readInt() != MAGIC) return null
                val n = inp.readInt()
                if (n < 0 || n > 5_000_000) return null
                val programs = arrayOfNulls<EpgProgram>(n)
                for (i in 0 until n) {
                    val start = inp.readLong()
                    val stop = inp.readLong()
                    val title = inp.readUTF()
                    val desc = inp.readUTF()
                    programs[i] = EpgProgram(
                        startTimeMs = start,
                        stopTimeMs = stop,
                        startTimeStr = formatLocalTime(start),
                        stopTimeStr = formatLocalTime(stop),
                        dateStr = formatLocalDate(start),
                        title = title,
                        desc = desc
                    )
                }
                val keys = inp.readInt()
                if (keys < 0 || keys > 2_000_000) return null
                val result = HashMap<String, MutableList<EpgProgram>>(keys * 2)
                for (k in 0 until keys) {
                    val key = inp.readUTF()
                    val cnt = inp.readInt()
                    val list = ArrayList<EpgProgram>(cnt)
                    for (j in 0 until cnt) {
                        val idx = inp.readInt()
                        list.add(programs[idx] ?: return null)
                    }
                    result[key] = list
                }
                result
            }
        } catch (_: Exception) {
            null
        }
    }
}
