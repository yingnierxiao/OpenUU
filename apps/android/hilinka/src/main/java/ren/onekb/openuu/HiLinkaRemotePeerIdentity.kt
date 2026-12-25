package ren.onekb.openuu

import org.json.JSONArray

/** 出站会话绑定已配对身份；allow_control 仅授权对方控制本机，不是出站连接权限。 */
object HiLinkaRemotePeerIdentity {
    /** 只接受唯一地址和完整身份；设备移除、身份替换或地址歧义时撤销已有会话。 */
    fun scope(directory:String,peers:JSONArray,target:String):String? {
        var found:String?=null
        for(index in 0 until peers.length()) {
            val peer=peers.optJSONObject(index)?:continue
            if(peer.optString("ip")!=target)continue
            if(found!=null)return null
            val id=peer.optString("device_id");val key=peer.optString("public_key");val fingerprint=peer.optString("certificate_fingerprint")
            if(id.isEmpty()||key.isEmpty()||fingerprint.isEmpty())return null
            found="$directory|$id|$key|$fingerprint"
        }
        return found
    }
}
