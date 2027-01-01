package ren.onekb.openuu

import java.io.File
import java.util.concurrent.atomic.AtomicLong

/** 诊断日志纯文件写入:容量上限强制生效。追加前预检"现有大小+本批字节",越限必须先轮转;
 *  轮转失败即计数并停止本批磁盘追加,绝不删除或覆盖非日志内容;失败批次进入有界内存缓冲,仍可供诊断。
 *  永不向调用方抛异常——诊断失败不得终止远控。
 *  容量上界:轮转可用时 remote.log 恒 ≤ maxBytes(越限批次先轮转、在新文件内写入);
 *  单批至多 BATCH_LIMIT 行固定格式文本,故磁盘上界为 maxBytes + 单批字节 + previous 一份旧文件。 */
class DiagnosticLogFile(val folder: File, private val maxBytes: Long = 262_144L) {
    val failures = AtomicLong()
    private val memoryLimit = 512
    private val memory = ArrayDeque<String>()

    fun writeAll(lines: List<String>) {
        if (lines.isEmpty()) return
        val payload = lines.joinToString("\n", postfix = "\n")
        val batchBytes = payload.toByteArray(Charsets.UTF_8).size
        try {
            val file = File(folder, "remote.log")
            val length = file.length()
            if (length > 0 && length + batchBytes > maxBytes && !rotate(file)) {
                // 越限且轮转失败:停止本批磁盘追加,不写穿上限;失败批次转入有界内存缓冲。
                failures.incrementAndGet()
                remember(lines)
                return
            }
            file.appendText(payload)
        } catch (error: Exception) {
            failures.incrementAndGet()
            remember(lines)
        }
    }

    /** 轮转成功才返回 true。previous 是目录时不触碰;delete 或 rename 失败立即返回,不重试、不覆盖。 */
    private fun rotate(file: File): Boolean {
        val previous = File(folder, "remote.previous.log")
        if (previous.isDirectory) return false
        if (previous.exists() && !previous.delete()) return false
        return file.renameTo(previous)
    }

    private fun remember(lines: List<String>) {
        synchronized(memory) {
            for (line in lines) {
                memory.addLast(line)
                while (memory.size > memoryLimit) memory.removeFirst()
            }
        }
    }

    /** 有界内存日志:磁盘写入受阻期间供诊断读取;内容只含固定事件与数字字段。 */
    fun memoryTail(): List<String> = synchronized(memory) { memory.toList() }
}