package ren.onekb.openuu

/** 有界队列丢帧后必须等待同一窗口的新关键帧，不能继续解码残缺引用链。 */
class HiLinkaRemoteFrameGate(private val capacity: Int = 6) {
    private var pending = 0
    private val waiting = HashSet<Int>()
    private val requests = HashSet<Int>()
    @Synchronized fun acquire(window: Int, flags: Int): Boolean {
        if (pending >= capacity) {
            waiting.add(window); requests.add(window); return false
        }
        if (window in waiting && flags and 1 == 0) { requests.add(window); return false }
        if (flags and 1 != 0) waiting.remove(window)
        pending++
        return true
    }
    @Synchronized fun release() { check(pending > 0); pending-- }
    @Synchronized fun takeRequests(): Set<Int> = requests.toSet().also { requests.clear() }
}
