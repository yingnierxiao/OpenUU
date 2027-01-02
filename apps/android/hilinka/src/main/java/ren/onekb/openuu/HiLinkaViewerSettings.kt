package ren.onekb.openuu

import android.content.Context
import org.json.JSONObject
import java.security.MessageDigest

/** 非秘密选项按账号与已验证设备隔离，校验失败不改变当前值。 */
class HiLinkaViewerSettings(context:Context,scope:String) {
    private val key=MessageDigest.getInstance("SHA-256").digest(scope.toByteArray(Charsets.UTF_8)).joinToString(""){"%02x".format(it)}
    private val store=context.getSharedPreferences("hilinka_remote_viewer",Context.MODE_PRIVATE)
    private var value=HiLinkaViewerOptions.normalized(runCatching{JSONObject(store.getString(key,"{}")!!)}.getOrDefault(JSONObject()),JSONObject())
    fun apply(input:JSONObject):JSONObject {
        val next=HiLinkaViewerOptions.normalized(value,input)
        store.edit().putString(key,next.toString()).apply();value=next
        return snapshot()
    }
    fun snapshot()=JSONObject(value.toString())
}
