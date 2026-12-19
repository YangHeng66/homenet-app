package app.homenet.control;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * UFI-TOOLS 的 kano-sign，和 src/lib/connectors/ufi.ts 的 ufiSign 一致（单测用同一组向量对照）。
 * 后台检查只读 /api/baseDeviceInfo，不需要中兴后台会话，所以只移植了签名。
 */
final class UfiSign {
    /** UFI-TOOLS 前端里写死的签名常量（公开源码 requests.js），不是用户凭据 */
    private static final String KEY = "minikano_kOyXz0Ciz4V7wR0IeKmJFYFQ20jd";

    private UfiSign() {}

    static String sign(String method, String path, String t) {
        try {
            Mac mac = Mac.getInstance("HmacMD5");
            mac.init(new SecretKeySpec(KEY.getBytes(StandardCharsets.UTF_8), "HmacMD5"));
            byte[] h = mac.doFinal(("minikano" + method + path + t).getBytes(StandardCharsets.UTF_8));
            byte[] a = sha256(slice(h, 0, 8));
            byte[] b = sha256(slice(h, 8, h.length));
            byte[] ab = new byte[a.length + b.length];
            System.arraycopy(a, 0, ab, 0, a.length);
            System.arraycopy(b, 0, ab, a.length, b.length);
            return hex(sha256(ab));
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    private static byte[] slice(byte[] src, int from, int to) {
        byte[] out = new byte[to - from];
        System.arraycopy(src, from, out, 0, out.length);
        return out;
    }

    static byte[] sha256(byte[] in) throws Exception {
        return MessageDigest.getInstance("SHA-256").digest(in);
    }

    static String hex(byte[] b) {
        StringBuilder sb = new StringBuilder(b.length * 2);
        for (byte x : b) sb.append(String.format("%02x", x));
        return sb.toString();
    }
}
