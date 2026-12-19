package app.homenet.control;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.Test;

/** 用例和 src/lib/watch.test.ts 对应，两边规则要一致 */
public class WatchRulesTest {
    private static WatchRules.Rules rules() {
        WatchRules.Rules r = new WatchRules.Rules();
        r.tempAbove = 60.0;
        r.exitExpect = "198.51.100.7";
        r.lineName = "AI 专线";
        return r;
    }

    private static WatchRules.Obs obs(Boolean router, Boolean mihomo, Boolean ufi) {
        WatchRules.Obs o = new WatchRules.Obs();
        Map<String, Boolean> m = new HashMap<>();
        if (router != null) m.put("router", router);
        if (mihomo != null) m.put("mihomo", mihomo);
        if (ufi != null) m.put("ufi", ufi);
        o.online = m;
        return o;
    }

    private static List<String> none() { return Collections.emptyList(); }

    @Test public void 别的设备在线这台不在线才提醒() {
        WatchRules.Result r = WatchRules.evaluate(obs(true, true, false), rules(), none());
        assertEquals(Arrays.asList("ufi"), r.active);
        assertEquals(1, r.alerts.size());
        assertEquals("F50 连不上", r.alerts.get(0).title);
    }

    @Test public void 全部连不上不提醒也不改状态() {
        assertTrue(WatchRules.evaluate(obs(false, false, false), rules(), none()).alerts.isEmpty());
        WatchRules.Result r = WatchRules.evaluate(obs(false, false, null), rules(), Arrays.asList("mihomo"));
        assertEquals(Arrays.asList("mihomo"), r.active);
        assertTrue(r.alerts.isEmpty());
    }

    @Test public void 恢复时发恢复提醒() {
        WatchRules.Result r = WatchRules.evaluate(obs(true, true, true), rules(), Arrays.asList("router"));
        assertTrue(r.active.isEmpty());
        assertEquals("路由器恢复了", r.alerts.get(0).title);
    }

    @Test public void 温度门限和回差() {
        WatchRules.Obs o = obs(true, true, true);
        o.temp = 61.5;
        assertEquals("F50 温度 61.5°", WatchRules.evaluate(o, rules(), none()).alerts.get(0).title);
        o.temp = 58.0;
        assertEquals(Arrays.asList("temp"), WatchRules.evaluate(o, rules(), Arrays.asList("temp")).active);
        o.temp = 57.0;
        assertTrue(WatchRules.evaluate(o, rules(), Arrays.asList("temp")).active.isEmpty());
    }

    @Test public void 出口不对提醒() {
        WatchRules.Obs o = obs(true, true, true);
        o.exitIp = "203.0.113.9";
        WatchRules.Alert a = WatchRules.evaluate(o, rules(), none()).alerts.get(0);
        assertEquals("AI 专线 出口不对", a.title);
        assertTrue(a.body.contains("203.0.113.9"));
        o.exitIp = null;
        assertEquals(Arrays.asList("exit"), WatchRules.evaluate(o, rules(), Arrays.asList("exit")).active);
    }

    @Test public void 解析出口() {
        assertEquals("203.0.113.9", WatchRules.parseExitIp("{\"ip\": \"203.0.113.9\", \"country\": \"US\"}"));
        assertEquals("203.0.113.9", WatchRules.parseExitIp("{\"query\":\"203.0.113.9\"}"));
        assertEquals("203.0.113.9", WatchRules.parseExitIp("fl=1\nip=203.0.113.9\nloc=US"));
        assertEquals("2001:db8::1", WatchRules.parseExitIp("2001:db8::1\n"));
        assertNull(WatchRules.parseExitIp("<html>"));
    }

    @Test public void 温度单位() {
        assertEquals(52.3, WatchRules.celsius(52300), 0.001);
        assertEquals(48.0, WatchRules.celsius(48), 0.001);
    }

    @Test public void UFI签名和TS一致() {
        // 期望值由 src/lib/connectors/ufi.ts 的 ufiSign('GET', '/api/baseDeviceInfo', '1795188000000') 算出
        assertEquals("09b52747531af403a12876ae5934bcb80780e02a3bf75b0eb6f4cb07dafd46b5", UfiSign.sign("GET", "/api/baseDeviceInfo", "1795188000000"));
    }
}
