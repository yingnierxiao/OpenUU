package ren.onekb.openuu

internal class DecoderRecovery(
    private val nowMs: () -> Long,
    private val request: () -> Unit,
    private val schedule: (Long) -> Unit,
    private val cancel: () -> Unit
) {
    private var waiting = true
    private var pending = false
    private var nextRequestMs = 0L

    fun reset() {
        waiting = true
        nextRequestMs = 0L
        cancelPending()
    }

    private fun cancelPending() {
        if (pending) cancel()
        pending = false
    }

    fun canQueue(isIdr: Boolean) = isIdr || !waiting

    fun onCodecStarted() {
        // A restart can happen while the previous loss is still waiting for its retry.
        waiting = true
    }

    fun onQueued(isIdr: Boolean) {
        if (!isIdr) return
        waiting = false
        cancelPending()
    }

    fun onLoss() {
        waiting = true
        if (pending) return
        val now = nowMs()
        if (now < nextRequestMs) {
            pending = true
            schedule(nextRequestMs - now)
        } else {
            nextRequestMs = now + 350L
            request()
        }
    }

    // An initial request may precede host capture startup. Retry once even
    // on a static desktop, cancelling as soon as the decoder accepts an IDR.
    fun awaitReference() {
        if (!waiting || pending || nowMs() < nextRequestMs) return
        onLoss()
        pending = true
        schedule(700L)
    }

    fun onRetry() {
        if (!pending) return
        pending = false
        onLoss()
    }
}

