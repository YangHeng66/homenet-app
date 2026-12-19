package app.homenet.control;

import android.Manifest;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.net.Uri;
import android.os.Build;
import android.os.Environment;
import android.provider.MediaStore;
import android.util.Base64;
import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.PermissionState;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import com.getcapacitor.annotation.Permission;
import com.getcapacitor.annotation.PermissionCallback;
import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStream;
import java.lang.ref.WeakReference;

/** 页面和原生之间的桥：通知权限、待确认改动的常驻通知、提醒通知、后台检查、手机网络状态。JS 端见 src/lib/notify.svelte.ts */
@CapacitorPlugin(name = "HomeNet", permissions = @Permission(strings = {Manifest.permission.POST_NOTIFICATIONS}, alias = "notifications"))
public class HomeNetPlugin extends Plugin {
    private static WeakReference<HomeNetPlugin> instance = new WeakReference<>(null);

    @Override
    public void load() {
        instance = new WeakReference<>(this);
        Notices.channels(getContext());
    }

    /** 通知按钮 → 页面；页面不在了返回 false */
    static boolean emitTxAction(String action) {
        HomeNetPlugin p = instance.get();
        if (p == null || p.getBridge() == null) return false;
        JSObject o = new JSObject();
        o.put("action", action);
        p.notifyListeners("txAction", o, true);
        return true;
    }

    private boolean granted() {
        // 安卓 13 以下通知不是运行时权限，看用户有没有在系统设置里关掉
        if (Build.VERSION.SDK_INT < 33) return Notices.enabled(getContext());
        return getPermissionState("notifications") == PermissionState.GRANTED;
    }

    /**
     * 把路由器配置备份这类文件存到“下载/HomeNet”。安卓 10 起走 MediaStore，不需要存储权限；
     * 8–9 存到 App 自己的外部目录（同样不需要权限，卸载 App 时会一起删掉）。
     */
    @PluginMethod
    public void saveFile(PluginCall call) {
        String name = call.getString("name", "");
        String data = call.getString("data", "");
        String mime = call.getString("mime", "application/octet-stream");
        if (!name.matches("[A-Za-z0-9][A-Za-z0-9._-]{0,99}")) { call.reject("文件名不合法"); return; }
        try {
            byte[] bytes = Base64.decode(data, Base64.DEFAULT);
            JSObject r = new JSObject();
            if (Build.VERSION.SDK_INT >= 29) {
                ContentResolver cr = getContext().getContentResolver();
                ContentValues v = new ContentValues();
                v.put(MediaStore.Downloads.DISPLAY_NAME, name);
                v.put(MediaStore.Downloads.MIME_TYPE, mime);
                v.put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/HomeNet");
                Uri uri = cr.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
                if (uri == null) { call.reject("创建文件失败"); return; }
                try (OutputStream o = cr.openOutputStream(uri)) {
                    if (o == null) { call.reject("打开文件失败"); return; }
                    o.write(bytes);
                }
                r.put("path", Environment.DIRECTORY_DOWNLOADS + "/HomeNet/" + name);
            } else {
                File dir = getContext().getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                if (dir == null) { call.reject("没有可写的存储"); return; }
                File f = new File(dir, name);
                try (FileOutputStream o = new FileOutputStream(f)) { o.write(bytes); }
                r.put("path", f.getAbsolutePath());
            }
            call.resolve(r);
        } catch (Exception e) {
            call.reject("保存失败：" + e.getMessage());
        }
    }

    @PluginMethod
    public void permission(PluginCall call) {
        if (granted() || !call.getBoolean("request", false) || Build.VERSION.SDK_INT < 33) {
            JSObject r = new JSObject();
            r.put("granted", granted());
            call.resolve(r);
            return;
        }
        requestPermissionForAlias("notifications", call, "permissionDone");
    }

    @PermissionCallback
    private void permissionDone(PluginCall call) {
        JSObject r = new JSObject();
        r.put("granted", granted());
        call.resolve(r);
    }

    @PluginMethod
    public void showPending(PluginCall call) {
        PendingService.show(getContext(), call.getString("title", ""), call.getString("body", ""),
            call.getLong("deadline", System.currentTimeMillis()), call.getBoolean("canKeep", false), call.getBoolean("canRevert", false));
        call.resolve();
    }

    @PluginMethod
    public void clearPending(PluginCall call) {
        PendingService.hide(getContext());
        call.resolve();
    }

    @PluginMethod
    public void notify(PluginCall call) {
        String ch = "alert".equals(call.getString("channel")) ? Notices.CH_ALERT : Notices.CH_RESULT;
        Notices.post(getContext(), call.getInt("id", 10), ch, call.getString("title", ""), call.getString("body", ""));
        call.resolve();
    }

    @PluginMethod
    public void setWatch(PluginCall call) {
        String cfg = call.getString("config");
        try {
            if (cfg == null) {
                WatchJob.cancel(getContext());
                WatchStore.clearConfig(getContext());
            } else {
                WatchStore.saveConfig(getContext(), cfg);
                WatchJob.schedule(getContext());
            }
            call.resolve();
        } catch (Exception e) {
            call.reject("后台检查设置失败：" + e.getMessage());
        }
    }

    @PluginMethod
    public void setActive(PluginCall call) {
        JSArray keys = call.getArray("keys", new JSArray());
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < keys.length(); i++) {
            if (i > 0) sb.append(',');
            sb.append(keys.optString(i));
        }
        WatchStore.setActive(getContext(), sb.toString());
        call.resolve();
    }

    @PluginMethod
    public void watchStatus(PluginCall call) {
        JSObject r = new JSObject();
        r.put("scheduled", WatchJob.scheduled(getContext()));
        long last = WatchStore.lastRun(getContext());
        if (last > 0) {
            r.put("lastRun", last);
            r.put("lastResult", WatchStore.lastResult(getContext()));
        }
        JSArray active = new JSArray();
        for (String k : WatchStore.active(getContext()).split(",")) if (!k.isEmpty()) active.put(k);
        r.put("active", active);
        call.resolve(r);
    }

    @PluginMethod
    public void runWatchNow(PluginCall call) {
        new Thread(() -> {
            WatchRunner.run(getContext());
            call.resolve();
        }, "homenet-watch-now").start();
    }

    @PluginMethod
    public void netInfo(PluginCall call) {
        NetState s = NetState.read();
        JSObject r = new JSObject();
        r.put("wifi", s.wifi);
        if (s.wifiIp != null) r.put("wifiIp", s.wifiIp);
        if (s.tailscaleIp != null) r.put("tailscaleIp", s.tailscaleIp);
        call.resolve(r);
    }
}
