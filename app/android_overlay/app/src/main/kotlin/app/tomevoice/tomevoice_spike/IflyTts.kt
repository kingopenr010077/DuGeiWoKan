package app.tomevoice.tomevoice_spike

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.iflytek.msc.MSC
import com.iflytek.msc.MSCSessionInfo
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The offline voices of 讯飞有声 (iFlytek's reader), made on the phone with no
 * network: libmsc.so and its .jet resources travel in the APK (the same
 * pieces 小佩朗读 uses, see that project's notes). 17 voices, each a .jet of
 * about 6 MB, unpacked from the APK the first time that voice is asked for.
 *
 * Nothing from the reader's books leaves the phone: the engine is asked for
 * a local synthesis (`ssm=1`) and answers with PCM. The appid is the
 * resource's own (5ef02a7c): any other makes the engine answer 11210
 * (MSP_ERROR_AUTH_APPID_NOT_MATCH) and say nothing.
 *
 * The app is 64-bit only here: libmsc.so is arm64-v8a, and the 32-bit build
 * has neither it nor the resources, so the voices are reported as absent.
 */
object IflyTts {
    private const val TAG = "IflyTts"
    private const val APP_ID = "5ef02a7c"
    private const val COMMON_JET = "pureXtts_common.jet"
    private const val SAMPLE_RATE = 16000
    private const val SERVER_URL = "http://dz-x2.xf-yun.com:1028/msp.do"
    private const val CHUNK = 2000

    /** label = the name people know it by; vcn = the engine's voice name. */
    private data class Voice(val label: String, val vcn: String, val hint: String)

    private val VOICES = listOf(
        Voice("小佩", "xiaopei", "中英混读 · 女声"),
        Voice("水哥", "xiaoxi", "小说演播 · 男声"),
        Voice("小媛", "xiaoyuan", "新闻 · 文章 · 女声"),
        Voice("刚哥", "xiaozhang", "新闻 · 文章 · 男声"),
        Voice("小师", "xiaoshi", "通用播报 · 女声"),
        Voice("芳芳", "xiaofang", "清亮女声 · 通用"),
        Voice("燕子", "xiaoyan", "新闻 · 文章 · 女声"),
        Voice("晓峰", "xiaofeng", "新闻播报 · 男声"),
        Voice("小雪", "xiaoxue", "小说 · 文章 · 女声"),
        Voice("晓倩", "xiaoqian", "东北方言 · 女声"),
        Voice("晓蓉", "xiaorong", "通用播报 · 女声"),
        Voice("小坤", "xiaokun", "河南方言 · 女声"),
        Voice("小莹", "xiaoying", "陕西方言 · 女声"),
        Voice("一平", "yiping", "新闻播报 · 女声"),
        Voice("小爱", "xiaoai_Novel", "小说演播 · 女声"),
        Voice("原野", "yuanye", "浑厚男声 · 通用"),
        Voice("叶子", "yezi", "温柔女声 · 通用"),
    )

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val unpacked = HashSet<String>()
    private var app: Context? = null
    private var voiceDir: File? = null

    @Volatile private var loadTried = false
    @Volatile private var loadError: String? = null
    @Volatile private var loggedIn = false
    @Volatile private var inited = false
    @Volatile private var stopAsked = false

    /** Called from ReadingCore: true when the call was one of these. */
    fun handle(call: MethodCall, result: MethodChannel.Result, context: Context?): Boolean {
        if (context != null && app == null) {
            app = context.applicationContext
            voiceDir = File(context.filesDir, "ifly/5ef02a7c").apply { mkdirs() }
        }
        return when (call.method) {
            "iflyVoices" -> {
                // A 32-bit install has no libmsc.so: say why, so the app can
                // show it rather than only "unavailable".
                val err = available()
                if (err != null) {
                    result.error("IFLY_UNAVAILABLE", err, null)
                } else {
                    result.success(voiceList())
                }
                true
            }
            "iflySynthesise" -> {
                synthesise(call.arguments as Map<*, *>, result)
                true
            }
            "iflyCancel" -> {
                cancel()
                result.success(null)
                true
            }
            else -> false
        }
    }

    /** Stop the sentence being made (a seek: nobody will hear it). */
    fun cancel() {
        stopAsked = true
    }

    private fun voiceList(): List<Map<String, Any?>> = VOICES.map {
        mapOf("vcn" to it.vcn, "label" to it.label, "hint" to it.hint)
    }

    /** Whether this phone's build can say a thing at all. */
    private fun available(): String? {
        if (!loadTried) {
            loadTried = true
            try {
                System.loadLibrary("msc")
            } catch (first: Throwable) {
                // Some installs keep the library only in the app's own
                // native directory; ask for that path before giving up.
                try {
                    val dir = app?.applicationInfo?.nativeLibraryDir
                    if (dir == null) throw first
                    System.load(File(dir, "libmsc.so").absolutePath)
                } catch (t: Throwable) {
                    loadError = "这版安装包没有内置讯飞离线引擎（仅 64 位版提供）：${t.message ?: first.message}"
                    Log.w(TAG, "libmsc.so did not load", t)
                }
            }
        }
        return loadError
    }

    private fun synthesise(args: Map<*, *>, result: MethodChannel.Result) {
        val text = (args["text"] as? String).orEmpty()
        val vcn = (args["vcn"] as? String).orEmpty()
        val speed = (args["speed"] as? Number)?.toDouble() ?: 1.0
        val out = (args["out"] as? String).orEmpty()
        val replied = AtomicBoolean(false)
        fun reply(block: () -> Unit) {
            if (replied.compareAndSet(false, true)) main.post(block)
        }
        val err = available()
        if (err != null) {
            result.error("IFLY_UNAVAILABLE", err, null)
            return
        }
        if (text.isBlank() || vcn.isEmpty()) {
            result.error("IFLY_EMPTY", "没有要朗读的文字", null)
            return
        }
        val voice = VOICES.firstOrNull { it.vcn == vcn }
        if (voice == null) {
            result.error("IFLY_NO_VOICE", "没有这个音色：$vcn", null)
            return
        }
        stopAsked = false
        worker.execute {
            try {
                val pcm = run(text, voice, speed)
                if (pcm.isEmpty()) {
                    reply { result.error("IFLY_FAILED", "合成失败", null) }
                    return@execute
                }
                val file = File(out)
                file.parentFile?.mkdirs()
                FileOutputStream(file).use { it.write(wavBytes(pcm)) }
                reply {
                    result.success(
                        mapOf(
                            "wavPath" to file.absolutePath,
                            "engineId" to "ifly.offline",
                            "rangeEvents" to emptyList<Map<String, Any?>>(),
                            "anchors" to emptyList<Map<String, Any?>>(),
                        )
                    )
                }
            } catch (t: Throwable) {
                Log.e(TAG, "synthesis failed", t)
                reply { result.error("IFLY_FAILED", t.message ?: t.toString(), null) }
            }
        }
    }

    @Throws(Exception::class)
    private fun run(text: String, voice: Voice, speed: Double): ByteArray {
        val dir = voiceDir ?: throw IllegalStateException("没有应用目录")
        unpack(COMMON_JET, dir)
        unpack("pureXtts_${voice.vcn}.jet", dir)
        if (!loggedIn) {
            val code = MSC.QMSPLogin(null, null, loginParams().toByteArray(Charsets.UTF_8))
            Log.i(TAG, "QMSPLogin = $code")
            if (code != 0) throw IllegalStateException("离线引擎登录失败（$code）")
            loggedIn = true
        }
        if (!inited) {
            val code = MSC.QTTSInit(loginParams().toByteArray(Charsets.UTF_8))
            Log.i(TAG, "QTTSInit = $code")
            if (code != 0) throw IllegalStateException("离线引擎初始化失败（$code）")
            inited = true
        }
        val out = ByteArrayOutputStream()
        var start = 0
        while (start < text.length) {
            if (stopAsked) break
            var end = minOf(text.length, start + CHUNK)
            if (end < text.length) {
                // A sentence's end, so a cut does not land mid-word.
                val stop = text.lastIndexOfAny(charArrayOf('。', '！', '？', '；', '\n', '.', '!', '?', ';'), end)
                if (stop > start + CHUNK / 2) end = stop + 1
            }
            val part = text.substring(start, end)
            start = end
            if (part.isBlank()) continue
            val pcm = one(part, voice, speed)
            if (pcm == null || pcm.isEmpty()) {
                if (out.size() == 0) return ByteArray(0)
                break
            }
            out.write(pcm)
        }
        return out.toByteArray()
    }

    private fun one(text: String, voice: Voice, speed: Double): ByteArray? {
        val info = MSCSessionInfo()
        val session = MSC.QTTSSessionBegin(sessionParams(voice, speed).toByteArray(Charsets.UTF_8), info)
        if (session == null || info.errorcode != 0) {
            Log.e(TAG, "session failed: ${info.errorcode}")
            return null
        }
        MSC.QTTSTextPut(session, text.toByteArray(Charsets.UTF_8))
        val out = ByteArrayOutputStream()
        var idle = 0
        while (!stopAsked) {
            val chunk = MSC.QTTSAudioGet(session, info)
            if (chunk != null && chunk.isNotEmpty()) {
                out.write(chunk)
                idle = 0
            } else {
                idle++
                if (info.errorcode != 0 || info.sesstatus == 2 || idle > 200) break
                try {
                    Thread.sleep(10)
                } catch (ignored: InterruptedException) {
                }
            }
            if (info.errorcode != 0 || info.sesstatus == 2) break
        }
        MSC.QTTSSessionEnd(session, "normal".toByteArray(Charsets.UTF_8))
        return if (out.size() == 0) null else out.toByteArray()
    }

    private fun unpack(name: String, dir: File) {
        if (!unpacked.add(name)) return
        val dst = File(dir, name)
        if (dst.isFile && dst.length() > 1024) return
        val context = app ?: throw IllegalStateException("没有应用上下文")
        context.assets.open(name).use { input ->
            FileOutputStream(dst).use { output -> input.copyTo(output, 65536) }
        }
    }

    private fun fileDesc(file: File) = "fo|${file.absolutePath}|0|${file.length()}"

    private fun loginParams(): String =
        "ver=2.7.3214,downfrom=77010006,net_type=wifi,net_subtype=,vad_enable=false,auth=1," +
            "dvc=|,imei=,sid=,tel_number=,appid=$APP_ID," +
            "osmanufact=${Build.MANUFACTURER},osmodel=${Build.MODEL}," +
            "osproduct=${Build.PRODUCT},osversion=${Build.VERSION.RELEASE},ossystem=Android," +
            "server_url=$SERVER_URL,timeout=10000\u0000"

    private fun sessionParams(voice: Voice, speed: Double): String {
        val dir = voiceDir ?: throw IllegalStateException("没有应用目录")
        val res = fileDesc(File(dir, COMMON_JET)) + ";" + fileDesc(File(dir, "pureXtts_${voice.vcn}.jet"))
        val rate = (speed * 55).toInt().coerceIn(20, 100)
        return "engine_type=purextts,tts_res_path=$res,voice_name=${voice.vcn}," +
            "speed=$rate,volume=100,sample_rate=$SAMPLE_RATE,rdn=0,ttp=text," +
            "server_url=$SERVER_URL,aue=raw,text_encoding=UTF8,ssm=1"
    }

    /** 16 kHz, mono, 16-bit PCM, with a WAV header in front. */
    private fun wavBytes(pcm: ByteArray): ByteArray {
        val out = ByteArray(pcm.size + 44)
        fun putString(at: Int, s: String) {
            for (i in s.indices) out[at + i] = s[i].code.toByte()
        }
        fun putInt(at: Int, v: Int) {
            out[at] = (v and 0xff).toByte()
            out[at + 1] = ((v shr 8) and 0xff).toByte()
            out[at + 2] = ((v shr 16) and 0xff).toByte()
            out[at + 3] = ((v shr 24) and 0xff).toByte()
        }
        fun putShort(at: Int, v: Int) {
            out[at] = (v and 0xff).toByte()
            out[at + 1] = ((v shr 8) and 0xff).toByte()
        }
        putString(0, "RIFF")
        putInt(4, 36 + pcm.size)
        putString(8, "WAVE")
        putString(12, "fmt ")
        putInt(16, 16)
        putShort(20, 1)
        putShort(22, 1)
        putInt(24, SAMPLE_RATE)
        putInt(28, SAMPLE_RATE * 2)
        putShort(32, 2)
        putShort(34, 16)
        putString(36, "data")
        putInt(40, pcm.size)
        System.arraycopy(pcm, 0, out, 44, pcm.size)
        return out
    }

    @Suppress("unused")
    private fun describe(v: Voice) = String.format(Locale.US, "%s (%s)", v.label, v.vcn)
}
