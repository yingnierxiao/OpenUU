package ren.onekb.openuu

/** 出站会话生命周期的纯状态机:生产代码与单元测试共用同一实现,不依赖 Android 运行时。
 *  connect.closed 与真实清理每个会话恰好执行一次;空闲(未配置、无会话)或已结束的
 *  清理是幂等空操作,会话句柄经 claimSession 认领后重复清理不能再取得。 */
class RemoteSessionLifecycle {
    /** 出站会话运行时句柄;0 表示无会话。 */
    @Volatile var viewer = 0L
    /** 租约到期(秒);0 表示未配置或已失效。 */
    @Volatile var leaseExpires = 0L

    private fun hasCleanupWork(): Boolean = viewer != 0L || leaseExpires > 0L

    /** 周期检查是否需要失效清理:仅当存在会话,或已配置的租约到期。未配置空闲恒为 false。 */
    fun shouldInvalidate(nowSeconds: Long): Boolean =
        leaseExpires <= nowSeconds && hasCleanupWork()

    /** 认领会话句柄用于清理:真实会话恰好成功一次;空闲或已结束返回 null,调用方不得记录 closed。 */
    fun claimSession(): Long? {
        val handle = viewer
        if (handle == 0L) return null
        viewer = 0L
        return handle
    }

    /** 失效入口:空闲(无会话且无租约)幂等空操作返回 false;否则清零租约,
     *  真实会话经 onClosed 恰好通知一次。返回是否执行了清理工作。 */
    fun invalidate(onClosed: (handle: Long) -> Unit): Boolean {
        if (!hasCleanupWork()) return false
        leaseExpires = 0L
        val handle = claimSession()
        if (handle != null) onClosed(handle)
        return true
    }
}