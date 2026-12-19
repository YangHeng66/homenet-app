package app.homenet.control;

import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;

/** 通知渠道和几种通知的样式 */
final class Notices {
    static final String CH_PENDING = "pending";
    static final String CH_ALERT = "alert";
    static final String CH_RESULT = "result";
    static final int ID_PENDING = 1;

    private Notices() {}

    static void channels(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        // 待确认的改动要一眼看到倒计时，但不需要响铃；提醒要弹出来
        NotificationChannel p = new NotificationChannel(CH_PENDING, "待确认的改动", NotificationManager.IMPORTANCE_DEFAULT);
        p.setDescription("改了 Wi-Fi、锁频等设置后的倒计时，不确认会自动恢复");
        p.setSound(null, null);
        NotificationChannel a = new NotificationChannel(CH_ALERT, "设备提醒", NotificationManager.IMPORTANCE_HIGH);
        a.setDescription("设备掉线、F50 温度过高、重点线路出口不对");
        NotificationChannel r = new NotificationChannel(CH_RESULT, "改动结果", NotificationManager.IMPORTANCE_DEFAULT);
        r.setDescription("待确认的改动保留或恢复后的结果");
        nm.createNotificationChannel(p);
        nm.createNotificationChannel(a);
        nm.createNotificationChannel(r);
    }

    static PendingIntent openApp(Context c) {
        Intent i = new Intent(c, MainActivity.class).setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        return PendingIntent.getActivity(c, 0, i, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    static boolean enabled(Context c) {
        return NotificationManagerCompat.from(c).areNotificationsEnabled();
    }

    /** 普通通知（提醒、结果）；没有通知权限时什么都不做 */
    static void post(Context c, int id, String channel, String title, String body) {
        if (!enabled(c)) return;
        channels(c);
        NotificationCompat.Builder b = new NotificationCompat.Builder(c, channel)
            .setSmallIcon(R.drawable.ic_stat_homenet)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(new NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(openApp(c))
            .setAutoCancel(true)
            .setPriority(CH_ALERT.equals(channel) ? NotificationCompat.PRIORITY_HIGH : NotificationCompat.PRIORITY_DEFAULT);
        try {
            NotificationManagerCompat.from(c).notify(id, b.build());
        } catch (SecurityException ignored) {
            // 安卓 13 起用户可以随时收回通知权限
        }
    }

    static boolean apiOk(int level) { return Build.VERSION.SDK_INT >= level; }
}
