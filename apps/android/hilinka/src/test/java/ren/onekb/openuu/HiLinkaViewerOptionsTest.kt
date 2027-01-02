package ren.onekb.openuu
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
class HiLinkaViewerOptionsTest {
    @Test fun defaultsMigrateAndUnrelatedPreferencesSurvive() {
        val before=HiLinkaViewerOptions.normalized(JSONObject("{\"input_mode\":\"pointer\"}"),JSONObject())
        assertTrue(before.getBoolean("auto_unlock"));assertFalse(before.getBoolean("audio"))
        val next=HiLinkaViewerOptions.normalized(before,JSONObject("{\"view_only\":true,\"bitrate\":14000,\"custom_bitrate\":true}"))
        assertEquals("pointer",next.getString("input_mode"));assertTrue(next.getBoolean("view_only"));assertEquals(14000,next.getInt("bitrate"))
        assertFalse(before.getBoolean("view_only"))
    }
    @Test fun invalidTypesAndRangesAreRejectedWithoutMutatingInput() {
        val before=HiLinkaViewerOptions.normalized(JSONObject(),JSONObject())
        for(text in listOf("{\"view_only\":1}","{\"bitrate\":100001}","{\"fps\":144}","{\"inject\":true}")) {
            try{HiLinkaViewerOptions.normalized(before,JSONObject(text));fail("invalid options accepted")}catch(expected:IllegalArgumentException){}
        }
        assertEquals(6000,before.getInt("bitrate"))
    }
}
