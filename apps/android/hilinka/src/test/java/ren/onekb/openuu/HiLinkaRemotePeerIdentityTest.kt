package ren.onekb.openuu

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** 回归主控与被控权限方向，避免手机未开启被控时误断出站连接。 */
class HiLinkaRemotePeerIdentityTest {
    /** 构造虚构配对身份，不使用设备上的真实凭据。 */
    private fun peer()=JSONObject().put("ip","10.0.0.102").put("device_id","test-mac").put("public_key","test-key").put("certificate_fingerprint","test-fingerprint").put("allow_control",false)

    /** 本机拒绝入站控制仍可控制已配对主机，切换入站权限不改变凭据归属。 */
    @Test fun outboundIdentityDoesNotDependOnInboundControlPermission() {
        val peer=peer();val peers=JSONArray().put(peer)
        val original=HiLinkaRemotePeerIdentity.scope("account-a",peers,"10.0.0.102")
        assertNotNull(original)
        peer.put("allow_control",true)
        assertEquals(original,HiLinkaRemotePeerIdentity.scope("account-a",peers,"10.0.0.102"))
    }

    /** 账号、设备身份或公钥变化必须改变归属，设备移除则撤销会话。 */
    @Test fun replacedOrRemovedIdentityCannotReuseTheSession() {
        val original=HiLinkaRemotePeerIdentity.scope("account-a",JSONArray().put(peer()),"10.0.0.102")
        for(field in listOf("device_id","public_key","certificate_fingerprint")) {
            assertNotEquals(original,HiLinkaRemotePeerIdentity.scope("account-a",JSONArray().put(peer().put(field,"changed")),"10.0.0.102"))
        }
        assertNotEquals(original,HiLinkaRemotePeerIdentity.scope("account-b",JSONArray().put(peer()),"10.0.0.102"))
        assertNull(HiLinkaRemotePeerIdentity.scope("account-a",JSONArray(),"10.0.0.102"))
    }

    /** 地址重复和身份字段缺失时禁止选择任意设备继续连接。 */
    @Test fun ambiguousOrIncompleteIdentityIsRejected() {
        assertNull(HiLinkaRemotePeerIdentity.scope("account-a",JSONArray().put(peer()).put(peer()),"10.0.0.102"))
        assertNull(HiLinkaRemotePeerIdentity.scope("account-a",JSONArray().put(peer().put("public_key","")),"10.0.0.102"))
    }
}
