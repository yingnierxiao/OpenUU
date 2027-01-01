package ren.onekb.openuu

import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** 远控日志纯编排:有界队列、单写线程、无锁读取快照。不依赖 Android 运行时,可独立单测并发行为。
 *  event 快路径只入队(无锁、无文件 I/O);写线程惰性启动且至多一个,启动锁与读取互不共享;
 *  read 先快照引用再在锁外做有界 I/O,日志页读取不会阻塞远控主线程。 */
class RemoteDiagnosticSink(private val folder: File, private val maxBytes: Long = 262_144L) {
    val file = DiagnosticLogFile(folder, maxBytes)
    private val queue = LinkedBlockingQueue<String>(QUEUE_CAPACITY)
    private val dropped = AtomicLong()
    private val loopFailures = AtomicLong()
    @Volatile private var writer: Thread? = null
    private val writerLock = Any()

    /** 主线程快路径:仅入队;队列满记 dropped,绝不阻塞、绝不抛异常。 */
    fun event(line: String) {
        if (!queue.offer(line)) {
            dropped.incrementAndGet()
            return
        }
        if (writer == null) startWriter()
    }

    private fun startWriter() {
        synchronized(writerLock) {
            if (writer == null) {
                val thread = Thread({ writeLoop() }, "hiLinka-remote-diag")
                thread.isDaemon = true
                thread.start()
                writer = thread
            }
        }
    }

    private fun writeLoop() {
        val batch = ArrayList<String>(BATCH_LIMIT)
        while (!Thread.currentThread().isInterrupted) {
            try {
                batch.clear()
                val first = queue.poll(1, TimeUnit.SECONDS) ?: continue
                batch.add(first)
                while (batch.size < BATCH_LIMIT) batch.add(queue.poll() ?: break)
                file.writeAll(batch)
            } catch (error: Exception) {
                loopFailures.incrementAndGet()
            }
        }
    }

    /** 快照引用后在锁外做有界 I/O;readText 可注入,供回归测试模拟阻塞或故障的文件读取。 */
    fun read(readText: (File) -> String): String {
        val content = LOG_FILE_NAMES.joinToString("\n") { name ->
            val target = File(folder, name)
            try {
                if (target.exists()) readText(target) else ""
            } catch (error: Exception) {
                ""
            }
        }
        val tail = file.memoryTail()
        return when {
            tail.isEmpty() -> content
            content.isEmpty() -> tail.joinToString("\n")
            else -> "$content\n${tail.joinToString("\n")}"
        }
    }

    fun droppedCount(): Long = dropped.get()

    fun writeFailures(): Long = file.failures.get() + loopFailures.get()

    companion object {
        const val QUEUE_CAPACITY = 512
        const val BATCH_LIMIT = 64
        val LOG_FILE_NAMES = listOf("remote.previous.log", "remote.log")
    }
}