package ren.onekb.openuu

import android.app.Activity
import android.app.AlertDialog
import android.app.PictureInPictureParams
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.util.Rational
import android.view.InputDevice
import android.widget.EditText
import android.text.InputType
import org.json.JSONArray
import org.json.JSONObject

/** 仅操作本机观看布局；不访问远端凭据，也不修改系统全局旋转策略。 */
class HiLinkaRemoteLocalControls(private val activity:Activity) {
    private val originalOrientation=activity.requestedOrientation
    fun rotate(){activity.requestedOrientation=if(activity.resources.configuration.orientation==Configuration.ORIENTATION_LANDSCAPE)ActivityInfo.SCREEN_ORIENTATION_PORTRAIT else ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE}
    fun pipSupported()=Build.VERSION.SDK_INT>=26&&activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
    fun pip(){check(pipSupported()){"此设备不支持画中画"};check(activity.enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(Rational(16,9)).build())){"请在系统设置允许 HiLinka 使用画中画"}}
    fun bitrate(current:Int,valid:()->Boolean,apply:(JSONObject)->Unit){
        val input=EditText(activity).apply{inputType=InputType.TYPE_CLASS_NUMBER;setText(current.toString());selectAll()}
        val dialog=AlertDialog.Builder(activity).setTitle("自定义码率（Kbps）").setMessage("256–100000 Kbps；只限制编码码率，不改变清晰度档位。")
            .setView(input).setNegativeButton("取消",null).setPositiveButton("应用",null).create()
        dialog.setOnShowListener{dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
            val n=input.text.toString().toIntOrNull()
            if(n==null||n !in 256..100000){input.error="请输入 256–100000";return@setOnClickListener}
            if(valid())apply(JSONObject().put("bitrate",n).put("custom_bitrate",true));dialog.dismiss()
        }}
        dialog.show()
    }
    /** 只报告实际连接的外设，手机扬声器播放不能冒充电脑麦克风设备。 */
    fun peripherals():JSONArray=JSONArray().apply {
        for(id in InputDevice.getDeviceIds()) {
            val device=InputDevice.getDevice(id)?:continue
            if(device.isVirtual)continue
            val sources=device.sources
            val kind=when {
                sources and InputDevice.SOURCE_GAMEPAD==InputDevice.SOURCE_GAMEPAD||sources and InputDevice.SOURCE_JOYSTICK==InputDevice.SOURCE_JOYSTICK->"gamepad"
                sources and InputDevice.SOURCE_MOUSE==InputDevice.SOURCE_MOUSE->"mouse"
                device.keyboardType==InputDevice.KEYBOARD_TYPE_ALPHABETIC->"keyboard"
                else->continue
            }
            if(length()<32)put(JSONObject().put("kind",kind).put("name",device.name.take(120)))
        }
    }
    fun showPeripherals(kind:String){val list=peripherals();val names=(0 until list.length()).map{list.getJSONObject(it)}.filter{it.optString("kind")==kind}.map{it.optString("name")};AlertDialog.Builder(activity).setTitle("已连接外设").setMessage(names.joinToString("\n").ifBlank{"未检测到此类外设，请先在系统蓝牙或 USB 设置连接。"}).setPositiveButton("确定",null).show()}
    fun close(){activity.requestedOrientation=originalOrientation}
}
