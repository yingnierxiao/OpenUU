package ren.onekb.openuu

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile

/** 远控日志只接受固定事件与数字字段，不接收密码、按键正文、挑战或令牌。 */
object HiLinkaRemoteDiagnostics {
    private var root: File? = null
    private val stages=setOf("connect.requested","connect.ready","connect.closed","video.first_frame","video.recovery","keyboard.open","keyboard.closed","mouse.mode","unlock.delivered","unlock.submitted","unlock.succeeded","unlock.failed","credential.encrypt_failed","credential.decrypt_failed")
    @Synchronized fun install(context: Context) { root=File(context.filesDir,"logs");root?.mkdirs() }
    @Synchronized fun event(stage: String, value: Long = 0) {
        if(stage !in stages)return
        val line="${System.currentTimeMillis()} INFO [remote.$stage] value=$value"
        Log.i("HiLinkaRemote",line)
        val folder=root?:return
        try {
            val file=File(folder,"remote.log")
            if(file.length()>262144){val previous=File(folder,"remote.previous.log");if(previous.exists())check(previous.delete());check(file.renameTo(previous))}
            file.appendText(line+"\n")
        } catch(error:java.io.IOException){Log.w("HiLinkaRemote","diagnostic_write_failed code=${error.javaClass.simpleName}")}
    }
    /** 读取量有上限，不能在主线程加载完整历史文件。 */
    @JvmStatic @Synchronized fun read(context: Context): JSONObject {
        install(context)
        val content=listOf("remote.previous.log","remote.log").map { name ->
            val file=File(root,name)
            if(!file.exists())"" else RandomAccessFile(file,"r").use { input->
                val start=(input.length()-65536).coerceAtLeast(0);input.seek(start)
                val bytes=ByteArray((input.length()-start).toInt());input.readFully(bytes)
                val text=bytes.toString(Charsets.UTF_8);if(start>0)text.substringAfter('\n',"")else text
            }
        }.joinToString("\n")
        return JSONObject().put("content",content).put("source","remote")
    }
}
