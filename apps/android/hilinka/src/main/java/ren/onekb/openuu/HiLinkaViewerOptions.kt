package ren.onekb.openuu

import org.json.JSONObject

/** 显示与输入选项的统一白名单；持久化前完成类型、枚举和范围验证。 */
object HiLinkaViewerOptions {
    private val defaults=mapOf<String,Any>("input_mode" to "touch","cursor" to true,"show_buttons" to true,"quality" to 2,"fps" to 30,"resolution" to 1920,
        "bitrate" to 6000,"custom_bitrate" to false,"view_only" to false,"audio" to false,"auto_unlock" to true,"auto_pip" to false,"pip_shortcut" to true,"toolbar_autohide" to false,"key_mapping" to false)
    fun normalized(previous:JSONObject,input:JSONObject):JSONObject {
        require(input.keys().asSequence().all{it in defaults}){"未知远控设置"}
        val next=JSONObject()
        for((key,default) in defaults){
            val value=if(input.has(key))input.get(key)else if(previous.has(key))previous.get(key)else default
            require(when(default){is Boolean->value is Boolean;is Int->value is Int;else->value is String}){"无效设置类型: $key"}
            next.put(key,value)
        }
        require(next.getString("input_mode") in setOf("touch","pointer")){"不支持的鼠标模式"}
        require(next.getInt("quality") in 1..5&&next.getInt("fps") in setOf(30,60)&&next.getInt("resolution") in setOf(960,1280,1920,2560)){"无效画质设置"}
        require(next.getInt("bitrate") in 256..100000){"码率范围为 256–100000 Kbps"}
        return next
    }
}
