package ren.onekb.openuu

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile

/** 远控日志只接受固定事件与数字字段,不接收密码、按键正文、挑战或令牌。
 *  编排委托 RemoteDiagnosticSink(纯类):event 快路径无锁无 I/O;read 快照引用后在锁外有界读取;
 *  install 使用独立锁。三者互不共享锁,日志页读取不会阻塞远控主线程。 */
object HiLinkaRemoteDiagnostics {
    private const val READ_LIMIT_BYTES = 65_536

    private val stages = setOf("connect.requested","connect.ready","connect.closed","video.first_frame","video.recovery","keyboard.open","keyboard.closed","mouse.mode","unlock.delivered","unlock.submitted","unlock.succeeded","unlock.failed","credential.encrypt_failed","credential.decrypt_failed")
    private val installLock = Any()
    @Volatile private var sink: RemoteDiagnosticSink? = null

    /** 幂等初始化;独立 installLock,不与 event/read 共享任何锁。 */
    fun install(context: Context) {
        if (sink != null) return
        synchronized(installLock) {
            if (sink != null) return
            val folder = File(context.filesDir, "logs")
            folder.mkdirs()
            sink = RemoteDiagnosticSink(folder)
        }
    }

    /** 主线程快路径:校验、logcat、入队;不做文件 I/O,不与读取共享锁。未初始化时丢弃(与旧行为一致)。 */
    fun event(stage: String, value: Long = 0) {
        if (stage !in stages) return
        val line = "${System.currentTimeMillis()} INFO [remote.$stage] value=$value"
        Log.i("HiLinkaRemote", line)
        sink?.event(line)
    }

    /** 每文件至多读 READ_LIMIT_BYTES 尾部;轮转竞态与文件故障只跳过该文件,不阻塞写入。 */
    @JvmStatic fun read(context: Context): JSONObject {
        install(context)
        val active = sink
        val content = active?.read(::tailOf).orEmpty()
        return JSONObject().put("content", content).put("source", "remote")
            .put("dropped", active?.droppedCount() ?: 0L)
            .put("write_failures", active?.writeFailures() ?: 0L)
    }

    /** 有界读取:只读文件尾部;从中间开始时丢弃可能截断的首行。 */
    private fun tailOf(file: File): String = RandomAccessFile(file, "r").use { input ->
        val start = (input.length() - READ_LIMIT_BYTES).coerceAtLeast(0)
        input.seek(start)
        val bytes = ByteArray((input.length() - start).toInt())
        input.readFully(bytes)
        val text = bytes.toString(Charsets.UTF_8)
        if (start > 0) text.substringAfter('\n', "") else text
    }
}