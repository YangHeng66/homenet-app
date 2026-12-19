package app.homenet.control;

import android.content.Context;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * 后台检查一次：按 src/lib/watch.ts 的 WatchConfig 探测设备，判定后发通知。
 * 只发只读请求：路由器首页、mihomo /version、UFI-TOOLS /api/baseDeviceInfo、出口核对地址。
 */
final class WatchRunner {
    private static final int TIMEOUT = 6000;
    private static final Map<String, Integer> ALERT_ID = new HashMap<>();
    static {
        ALERT_ID.put("router", 11); ALERT_ID.put("mihomo", 12); ALERT_ID.put("ufi", 13); ALERT_ID.put("temp", 14); ALERT_ID.put("exit", 15);
    }

    private WatchRunner() {}

    static final class Resp { int status; String body; }

    /** 有 HTTP 响应就返回（不管状态码），连不上返回 null */
    static Resp get(String url, Map<String, String> headers) {
        HttpURLConnection c = null;
        try {
            c = (HttpURLConnection) new URL(url).openConnection();
            c.setConnectTimeout(TIMEOUT);
            c.setReadTimeout(TIMEOUT);
            c.setInstanceFollowRedirects(false);
            if (headers != null) for (Map.Entry<String, String> h : headers.entrySet()) c.setRequestProperty(h.getKey(), h.getValue());
            Resp r = new Resp();
            r.status = c.getResponseCode();
            InputStream in = r.status < 400 ? c.getInputStream() : c.getErrorStream();
            r.body = in == null ? "" : read(in);
            return r;
        } catch (Exception e) {
            return null;
        } finally {
            if (c != null) c.disconnect();
        }
    }

    private static String read(InputStream in) throws Exception {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        byte[] buf = new byte[4096];
        int n, total = 0;
        while ((n = in.read(buf)) > 0 && total < 256 * 1024) { out.write(buf, 0, n); total += n; }
        in.close();
        return new String(out.toByteArray(), StandardCharsets.UTF_8);
    }

    /** 读 F50 主板温度，和 ufi.ts 的 parseTemps 取 board 的方式一样 */
    static Double boardTemp(String body) {
        try {
            JSONObject info = new JSONObject(body);
            Object raw = info.opt("cpu_temp_list");
            JSONArray zones = raw instanceof JSONArray ? (JSONArray) raw : raw instanceof String ? new JSONArray((String) raw) : null;
            if (zones != null) {
                for (int i = 0; i < zones.length(); i++) {
                    JSONObject z = zones.optJSONObject(i);
                    if (z != null && z.optString("type").toLowerCase().contains("board")) return WatchRules.celsius(z.optDouble("temp"));
                }
            }
            if (info.has("cpu_temp")) return WatchRules.celsius(info.optDouble("cpu_temp"));
        } catch (Exception ignored) {
            // 采集失败时字段不是合法 JSON
        }
        return null;
    }

    /** 跑一次检查，返回给“更多”页看的结果文字 */
    static String run(Context ctx) {
        String json = WatchStore.loadConfig(ctx);
        if (json == null) return "没有配置";
        long now = System.currentTimeMillis();
        try {
            JSONObject cfg = new JSONObject(json);
            WatchRules.Obs obs = new WatchRules.Obs();
            obs.online = new HashMap<>();

            String router = cfg.optString("router", "");
            if (!router.isEmpty()) obs.online.put("router", get(router + "/", null) != null);
            String mihomo = cfg.optString("mihomo", "");
            if (!mihomo.isEmpty()) obs.online.put("mihomo", get(mihomo, null) != null);
            JSONObject ufi = cfg.optJSONObject("ufi");
            if (ufi != null) {
                String path = "/api/baseDeviceInfo";
                String t = String.valueOf(System.currentTimeMillis());
                Map<String, String> h = new HashMap<>();
                h.put("authorization", ufi.optString("token"));
                h.put("kano-t", t);
                h.put("kano-sign", UfiSign.sign("GET", path, t));
                Resp r = get(ufi.optString("url") + path, h);
                obs.online.put("ufi", r != null);
                if (r != null && r.status == 200) obs.temp = boardTemp(r.body);
            }

            WatchRules.Rules rules = new WatchRules.Rules();
            JSONObject rj = cfg.optJSONObject("rules");
            rules.offline = rj == null || rj.optBoolean("offline", true);
            rules.tempAbove = rj != null && !rj.isNull("tempAbove") && rj.has("tempAbove") ? rj.optDouble("tempAbove") : null;
            JSONObject exit = cfg.optJSONObject("exit");
            if (exit != null) {
                rules.exitExpect = exit.optString("expect");
                rules.lineName = exit.optString("name", "重点线路");
                // 只有手机连着家里 Wi-Fi、路由器在线时，手机流量才经过家里的 mihomo，出口核对才准
                NetState net = NetState.read();
                if (net.wifi && !Boolean.FALSE.equals(obs.online.get("router"))) {
                    Resp r = get(exit.optString("url"), null);
                    if (r != null && r.status == 200) obs.exitIp = WatchRules.parseExitIp(r.body);
                }
            }

            String csv = WatchStore.active(ctx);
            List<String> prev = csv.isEmpty() ? new ArrayList<>() : new ArrayList<>(Arrays.asList(csv.split(",")));
            WatchRules.Result res = WatchRules.evaluate(obs, rules, prev);
            WatchStore.setActive(ctx, String.join(",", res.active));
            for (WatchRules.Alert a : res.alerts) {
                Integer id = ALERT_ID.get(a.key);
                Notices.post(ctx, id == null ? 10 : id, Notices.CH_ALERT, a.title, a.body);
            }
            boolean anyUp = obs.online.containsValue(Boolean.TRUE);
            String text = !anyUp && !obs.online.isEmpty() ? "设备都连不上（手机可能不在家）"
                : res.active.isEmpty() ? "正常" : res.active.size() + " 项异常";
            WatchStore.setLast(ctx, now, text);
            return text;
        } catch (Exception e) {
            WatchStore.setLast(ctx, now, "出错：" + e.getMessage());
            return "出错";
        }
    }
}
