package app.homenet.control;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.Collections;

/**
 * 手机当前的网络：Wi-Fi 网卡有没有 IPv4、有没有 Tailscale 分的 100.64.0.0/10 地址。
 * 直接看网卡，不需要 ACCESS_NETWORK_STATE 之类的权限。
 */
final class NetState {
    boolean wifi;
    /** Wi-Fi 网卡的 IPv4，用来在路由器的设备列表里认出“本机” */
    String wifiIp;
    String tailscaleIp;

    static NetState read() {
        NetState s = new NetState();
        try {
            for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!ni.isUp()) continue;
                String name = ni.getName();
                for (InetAddress a : Collections.list(ni.getInetAddresses())) {
                    if (!(a instanceof Inet4Address)) continue;
                    byte[] b = a.getAddress();
                    int o1 = b[0] & 0xff, o2 = b[1] & 0xff;
                    if (o1 == 100 && o2 >= 64 && o2 <= 127) s.tailscaleIp = a.getHostAddress();
                    else if (name.startsWith("wlan")) {
                        s.wifi = true;
                        if (s.wifiIp == null) s.wifiIp = a.getHostAddress();
                    }
                }
            }
        } catch (Exception ignored) {
            // 读不到就当都没有
        }
        return s;
    }
}
