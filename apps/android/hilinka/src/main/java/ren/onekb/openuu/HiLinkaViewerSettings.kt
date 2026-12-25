package ren.onekb.openuu

import android.content.Context
import org.json.JSONObject
import java.security.MessageDigest

/** 仅保存非秘密显示与输入设置，按账号目录和已验证的设备身份隔离。 */
class HiLinkaViewerSettings(context:Context,scope:String) {
    private val key=MessageDigest.getInstance("SHA-256").digest(scope.toByteArray(Charsets.UTF_8)).joinToString(""){"%02x".format(it)}
    private val store=context.getSharedPreferences("hilinka_remote_viewer",Context.MODE_PRIVATE)
    private var value=runCatching{JSONObject(store.getString(key,"{}")!!)}.getOrDefault(JSONObject())
    init { apply(JSONObject()) }
    /** 只接受固定枚举和布尔值，防止损坏配置进入视频或输入链路。 */
    fun apply(input:JSONObject):JSONObject {
        val previous=value
        value=JSONObject(previous.toString())
        try {
        for(name in arrayOf("input_mode","cursor","show_buttons","quality","fps","resolution"))if(input.has(name))value.put(name,input.get(name))
        require(value.optString("input_mode","touch") in setOf("touch","pointer")){"不支持的鼠标模式"}
        require(value.optInt("quality",2) in 1..5){"不支持的画质"}
        require(value.optInt("fps",30) in setOf(30,60)){"不支持的帧率"}
        require(value.optInt("resolution",1920) in setOf(960,1280,1920,2560)){"不支持的分辨率"}
        for(name in arrayOf("cursor","show_buttons"))if(value.has(name))require(value.get(name) is Boolean){"无效设置"}
        val normalized=snapshot();store.edit().putString(key,normalized.toString()).apply();return normalized
        }catch(error:Exception){value=previous;throw error}
    }
    /** 返回副本，页面不能修改原生持有的设置对象。 */
    fun snapshot()=JSONObject().put("input_mode",value.optString("input_mode","touch")).put("cursor",value.optBoolean("cursor",true)).put("show_buttons",value.optBoolean("show_buttons",true)).put("quality",value.optInt("quality",2)).put("fps",value.optInt("fps",30)).put("resolution",value.optInt("resolution",1920))
}
