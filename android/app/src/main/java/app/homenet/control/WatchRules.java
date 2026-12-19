package app.homenet.control;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 定期检查的判定规则，src/lib/watch.ts 的 evaluate 的 Java 版。改规则时两边一起改，单测用例保持一致。
 * 纯 Java，不依赖安卓类，可以在本机 JVM 上跑单测。
 */
final class WatchRules {
    static final String[] MODS = {"router", "mihomo", "ufi"};
    private static final String[] ORDER = {"router", "mihomo", "ufi", "temp", "exit"};
    private static final double TEMP_HYST = 3;

    static final class Rules {
        boolean offline = true;
        /** null 表示不检查温度 */
        Double tempAbove;
        String exitExpect;
        String lineName = "重点线路";
    }

    static final class Obs {
        /** 模块 → 在线；没检查的模块不放 */
        Map<String, Boolean> online;
        Double temp;
        String exitIp;
    }

    static final class Alert {
        final String key;
        final boolean on;
        final String title;
        final String body;
        Alert(String key, boolean on, String title, String body) { this.key = key; this.on = on; this.title = title; this.body = body; }
    }

    static final class Result {
        final List<String> active;
        final List<Alert> alerts;
        Result(List<String> active, List<Alert> alerts) { this.active = active; this.alerts = alerts; }
    }

    private WatchRules() {}

    private static String name(String m) {
        switch (m) {
            case "router": return "路由器";
            case "mihomo": return "代理内核";
            default: return "F50 ";
        }
    }

    private static String downHint(String m) {
        switch (m) {
            case "router": return "别的设备正常，路由器的管理接口没有响应";
            case "mihomo": return "路由器正常，代理的控制接口没有响应，nikki 可能停了";
            default: return "别的设备正常，UFI-TOOLS 没有响应，F50 可能掉电或重启了";
        }
    }

    static String fmt(double d) {
        return d == Math.rint(d) ? String.valueOf((long) d) : String.valueOf(d);
    }

    static Result evaluate(Obs obs, Rules rules, List<String> prev) {
        Set<String> was = new LinkedHashSet<>(prev);
        Set<String> now = new LinkedHashSet<>(prev);

        boolean anyUp = false;
        for (String m : MODS) if (Boolean.TRUE.equals(obs.online.get(m))) anyUp = true;
        for (String m : MODS) {
            if (!rules.offline) { now.remove(m); continue; }
            Boolean up = obs.online.get(m);
            if (up == null || !anyUp) continue;
            if (up) now.remove(m); else now.add(m);
        }

        if (rules.tempAbove == null) now.remove("temp");
        else if (obs.temp != null) {
            if (obs.temp >= rules.tempAbove) now.add("temp");
            else if (obs.temp <= rules.tempAbove - TEMP_HYST) now.remove("temp");
        }

        if (rules.exitExpect == null || rules.exitExpect.isEmpty()) now.remove("exit");
        else if (obs.exitIp != null && !obs.exitIp.isEmpty()) {
            if (obs.exitIp.equals(rules.exitExpect)) now.remove("exit"); else now.add("exit");
        }

        List<Alert> alerts = new ArrayList<>();
        List<String> active = new ArrayList<>();
        for (String k : ORDER) {
            boolean on = now.contains(k);
            if (on) active.add(k);
            if (on == was.contains(k)) continue;
            if (k.equals("temp")) {
                alerts.add(on
                    ? new Alert(k, true, "F50 温度 " + fmt(obs.temp) + "°", "超过提醒门限 " + fmt(rules.tempAbove) + "°，F50 到一定温度会自己限速")
                    : new Alert(k, false, "F50 温度降下来了", "现在 " + fmt(obs.temp) + "°"));
            } else if (k.equals("exit")) {
                alerts.add(on
                    ? new Alert(k, true, rules.lineName + " 出口不对", "现在是 " + obs.exitIp + "，应为 " + rules.exitExpect)
                    : new Alert(k, false, rules.lineName + " 出口恢复正常", "出口 " + obs.exitIp));
            } else {
                alerts.add(on
                    ? new Alert(k, true, name(k) + "连不上", downHint(k))
                    : new Alert(k, false, name(k) + "恢复了", "又能连上了"));
            }
        }
        return new Result(active, alerts);
    }

    /** 出口核对地址的响应 → IP（JSON 的 ip / query / origin / ip_addr、cdn-cgi/trace 的 ip=、纯文本 IP），对应 mihomo.ts 的 parseExit */
    static String parseExitIp(String body) {
        if (body == null) return null;
        String t = body.trim();
        String ip = null;
        if (t.startsWith("{")) {
            for (String f : new String[] {"ip", "query", "origin", "ip_addr"}) {
                java.util.regex.Matcher m = java.util.regex.Pattern.compile("\"" + f + "\"\\s*:\\s*\"([^\"]+)\"").matcher(t);
                if (m.find()) { ip = m.group(1).trim(); break; }
            }
        } else {
            for (String line : t.split("\n")) if (line.startsWith("ip=")) ip = line.substring(3).trim();
            if (ip == null) ip = t;
        }
        return ip != null && ip.matches("[0-9a-fA-F.:]{3,45}") ? ip : null;
    }

    /** thermal 读数有的机型是毫摄氏度，对应 ufi.ts 的 celsius */
    static double celsius(double n) {
        return Math.round((n > 1000 ? n / 1000 : n) * 10) / 10.0;
    }
}
