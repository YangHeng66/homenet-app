package app.homenet.control;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/**
 * 后台检查的配置和状态。配置里有 UFI-TOOLS 口令的哈希（它本身就是鉴权头），
 * 用 AndroidKeyStore 里不可导出的 AES 密钥加密后再存，SharedPreferences 里没有明文。
 */
final class WatchStore {
    private static final String PREFS = "homenet.watch";
    private static final String ALIAS = "homenet.watch";

    private WatchStore() {}

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    private static SecretKey key() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(ALIAS)) return ((KeyStore.SecretKeyEntry) ks.getEntry(ALIAS, null)).getSecretKey();
        KeyGenerator g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        g.init(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .build());
        return g.generateKey();
    }

    static void saveConfig(Context c, String json) throws Exception {
        Cipher ci = Cipher.getInstance("AES/GCM/NoPadding");
        ci.init(Cipher.ENCRYPT_MODE, key());
        byte[] iv = ci.getIV();
        byte[] ct = ci.doFinal(json.getBytes(StandardCharsets.UTF_8));
        byte[] all = new byte[iv.length + ct.length];
        System.arraycopy(iv, 0, all, 0, iv.length);
        System.arraycopy(ct, 0, all, iv.length, ct.length);
        prefs(c).edit().putString("config", Base64.encodeToString(all, Base64.NO_WRAP)).apply();
    }

    static String loadConfig(Context c) {
        String s = prefs(c).getString("config", null);
        if (s == null) return null;
        try {
            byte[] all = Base64.decode(s, Base64.NO_WRAP);
            Cipher ci = Cipher.getInstance("AES/GCM/NoPadding");
            ci.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, all, 0, 12));
            return new String(ci.doFinal(all, 12, all.length - 12), StandardCharsets.UTF_8);
        } catch (Exception e) {
            return null;
        }
    }

    static void clearConfig(Context c) {
        prefs(c).edit().remove("config").apply();
    }

    static String active(Context c) { return prefs(c).getString("active", ""); }

    static void setActive(Context c, String csv) { prefs(c).edit().putString("active", csv).apply(); }

    static void setLast(Context c, long at, String result) {
        prefs(c).edit().putLong("lastRun", at).putString("lastResult", result).apply();
    }

    static long lastRun(Context c) { return prefs(c).getLong("lastRun", 0); }

    static String lastResult(Context c) { return prefs(c).getString("lastResult", ""); }
}
