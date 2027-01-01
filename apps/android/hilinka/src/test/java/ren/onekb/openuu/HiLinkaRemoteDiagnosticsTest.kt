package ren.onekb.openuu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** 诊断写入必须守住容量上限与并发约束:轮转/追加失败要计数、停止本批磁盘追加、不触碰非日志目录;
 *  读取不得阻塞事件提交;有界内存继续供诊断。 */
class HiLinkaRemoteDiagnosticsTest {
    private fun tempFolder(): File = Files.createTempDirectory("hiLinka-diag").toFile()

    // ---------- 容量上限 ----------

    @Test fun rotationFailureStopsDiskGrowthAndStaysObservable() {
        val folder = tempFolder()
        val writer = DiagnosticLogFile(folder, maxBytes = 64L)
        File(folder, "remote.log").writeText("x".repeat(200))
        val blocker = File(folder, "remote.previous.log")
        blocker.mkdirs()
        File(blocker, "hold.txt").writeText("hold") // 非日志目录:不得被删除或覆盖
        val before = File(folder, "remote.log").length()
        repeat(5) { writer.writeAll(listOf("line-$it")) }
        assertEquals(before, File(folder, "remote.log").length()) // 多轮失败后磁盘不再增长
        assertTrue(writer.failures.get() >= 5) // 失败可观测
        assertTrue(File(blocker, "hold.txt").exists())
        assertEquals(listOf("line-0", "line-1", "line-2", "line-3", "line-4"), writer.memoryTail())
    }

    @Test fun memoryBufferIsBounded() {
        val folder = tempFolder()
        val writer = DiagnosticLogFile(folder, maxBytes = 64L)
        File(folder, "remote.log").writeText("x".repeat(200))
        File(folder, "remote.previous.log").mkdirs() // 轮转必失败
        repeat(2000) { writer.writeAll(listOf("line-$it")) }
        val tail = writer.memoryTail()
        assertTrue(tail.size <= 512)
        assertEquals("line-1999", tail.last())
    }

    @Test fun renameFailureStopsAppendsAndCounts() {
        val folder = tempFolder()
        val writer = DiagnosticLogFile(folder, maxBytes = 64L)
        File(folder, "remote.log").writeText("y".repeat(100))
        folder.setReadOnly() // delete/rename 必失败
        try {
            writer.writeAll(listOf("blocked"))
            assertTrue(writer.failures.get() > 0)
            assertEquals(100L, File(folder, "remote.log").length())
            assertEquals(listOf("blocked"), writer.memoryTail())
        } finally {
            folder.setWritable(true)
        }
    }

    @Test fun nearThresholdBatchRotatesBeforeExceedingCap() {
        val folder = tempFolder()
        val writer = DiagnosticLogFile(folder, maxBytes = 256L)
        val line = "x".repeat(60) // 每批 61 字节
        repeat(4) { writer.writeAll(listOf(line)) } // 244 字节,未越限,不轮转
        assertEquals(244L, File(folder, "remote.log").length())
        writer.writeAll(listOf("y".repeat(60))) // 244+61=305 > 256:必须先轮转再写入
        assertTrue(File(folder, "remote.log").length() <= 256) // 接近阈值的批次也不写穿上限
        assertEquals(244L, File(folder, "remote.previous.log").length()) // 旧内容完整轮转保留
        assertEquals(0L, writer.failures.get())
        assertEquals(emptyList<String>(), writer.memoryTail())
    }

    @Test fun rotationSuccessStartsFreshFile() {
        val folder = tempFolder()
        val writer = DiagnosticLogFile(folder, maxBytes = 64L)
        File(folder, "remote.log").writeText("z".repeat(100))
        writer.writeAll(listOf("fresh"))
        assertEquals("z".repeat(100), File(folder, "remote.previous.log").readText())
        assertEquals("fresh\n", File(folder, "remote.log").readText())
        assertEquals(0L, writer.failures.get())
        assertEquals(emptyList<String>(), writer.memoryTail())
    }

    @Test fun appendFailureIsCountedAndNeverThrows() {
        val folder = tempFolder()
        File(folder, "remote.log").mkdirs() // 目录占位:appendText 必失败
        val writer = DiagnosticLogFile(folder)
        writer.writeAll(listOf("boom"))
        assertTrue(writer.failures.get() > 0)
    }

    @Test fun batchAppendsInOrderWithOneCall() {
        val folder = tempFolder()
        DiagnosticLogFile(folder).writeAll(listOf("a", "b", "c"))
        assertEquals("a\nb\nc\n", File(folder, "remote.log").readText())
    }

    @Test fun emptyBatchIsNoOp() {
        val folder = tempFolder()
        DiagnosticLogFile(folder).writeAll(emptyList())
        assertFalse(File(folder, "remote.log").exists())
    }

    // ---------- 并发:读取不得阻塞事件提交 ----------

    @Test fun blockingReadNeverBlocksEventSubmission() {
        val folder = tempFolder()
        File(folder, "remote.log").writeText("seed\n") // 保证 read 实际进入文件读取
        val sink = RemoteDiagnosticSink(folder)
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val reader = Thread {
            sink.read { entered.countDown(); release.await(10, TimeUnit.SECONDS); "" }
        }.apply { isDaemon = true; start() }
        assertTrue(entered.await(5, TimeUnit.SECONDS)) // read 已阻塞在文件 I/O 中
        val executor = Executors.newSingleThreadExecutor()
        val submitted = executor.submit { repeat(500) { sink.event("event-$it") } }
        try {
            submitted.get(3, TimeUnit.SECONDS) // 若 event 等待读取锁,此处超时失败
        } finally {
            executor.shutdownNow()
        }
        assertEquals(0L, sink.droppedCount())
        release.countDown()
        reader.join(5_000)
        assertFalse(reader.isAlive)
        // 端到端:读取结束后写线程把全部事件落盘,证明链路在并发读取下仍工作
        val deadline = System.currentTimeMillis() + 10_000
        var flushed = false
        while (System.currentTimeMillis() < deadline && !flushed) {
            flushed = File(folder, "remote.log").readText().contains("event-499")
            if (!flushed) Thread.sleep(100)
        }
        assertTrue(flushed)
    }

    @Test fun concurrentFirstEventsStartExactlyOneWriter() {
        val folder = tempFolder()
        val sink = RemoteDiagnosticSink(folder)
        val before = Thread.getAllStackTraces().keys.count { it.name == "hiLinka-remote-diag" }
        val total = 16 * 50 // 突发可以超过 512 队列容量:允许丢弃,但计数必须自洽
        val gate = CountDownLatch(1)
        val workers = (1..16).map { index ->
            Thread {
                gate.await()
                repeat(50) { sink.event("boot-$index-$it") }
            }
        }
        workers.forEach { it.start() }
        gate.countDown()
        workers.forEach { it.join(5_000) }
        val after = Thread.getAllStackTraces().keys.count { it.name == "hiLinka-remote-diag" }
        assertEquals(before + 1, after) // 并发首发事件恰好创建一个写线程,不因并发重复启动
        val dropped = sink.droppedCount()
        assertTrue(dropped <= total)
        // 接收计数 = 总量 - 丢弃;最终落盘行数必须等于接收数(写失败会另记 failures,此处磁盘可写)
        val deadline = System.currentTimeMillis() + 15_000
        var written = -1L
        while (System.currentTimeMillis() < deadline) {
            written = RemoteDiagnosticSink.LOG_FILE_NAMES.sumOf { name ->
                val file = File(folder, name)
                if (file.exists()) file.readLines().count { it.startsWith("boot-") }.toLong() else 0L
            }
            if (written >= total - dropped) break
            Thread.sleep(100)
        }
        assertEquals(total - dropped, written)
        assertEquals(0L, sink.writeFailures())
    }
}