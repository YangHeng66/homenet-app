package app.homenet.control;

import android.app.Notification;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Build;
import android.os.IBinder;
import androidx.core.app.NotificationCompat;
import androidx.core.app.ServiceCompat;
import androidx.core.content.ContextCompat;

/**
 * 有待确认的改动时的前台服务：常驻通知（系统自己走的倒计时 + 保留 / 撤销按钮），
 * 同时让进程在后台不被冻结，App 的计时和网络检测能接着跑（切到系统设置去重连 Wi-Fi 的场景）。
 * 安卓 14 起用 shortService 类型（最长约 3 分钟，正好覆盖 60–90 秒的倒计时），不需要额外权限。
 */
public class PendingService extends Service {
    static final String EXTRA_TITLE = "title";
    static final String EXTRA_BODY = "body";
    static final String EXTRA_DEADLINE = "deadline";
    static final String EXTRA_KEEP = "keep";
    static final String EXTRA_REVERT = "revert";

    static void show(Context c, String title, String body, long deadline, boolean keep, boolean revert) {
        Intent i = new Intent(c, PendingService.class)
            .putExtra(EXTRA_TITLE, title).putExtra(EXTRA_BODY, body).putExtra(EXTRA_DEADLINE, deadline)
            .putExtra(EXTRA_KEEP, keep).putExtra(EXTRA_REVERT, revert);
        ContextCompat.startForegroundService(c, i);
    }

    static void hide(Context c) {
        c.stopService(new Intent(c, PendingService.class));
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent == null) { stopSelf(); return START_NOT_STICKY; }
        Notices.channels(this);
        long deadline = intent.getLongExtra(EXTRA_DEADLINE, System.currentTimeMillis());
        NotificationCompat.Builder b = new NotificationCompat.Builder(this, Notices.CH_PENDING)
            .setSmallIcon(R.drawable.ic_stat_homenet)
            .setContentTitle(intent.getStringExtra(EXTRA_TITLE))
            .setContentText(intent.getStringExtra(EXTRA_BODY))
            .setStyle(new NotificationCompat.BigTextStyle().bigText(intent.getStringExtra(EXTRA_BODY)))
            .setContentIntent(Notices.openApp(this))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setWhen(deadline)
            .setShowWhen(true)
            .setUsesChronometer(true)
            .setChronometerCountDown(true)
            // 进程意外死掉时通知不会一直挂着
            .setTimeoutAfter(Math.max(5_000, deadline - System.currentTimeMillis() + 10_000))
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE);
        if (intent.getBooleanExtra(EXTRA_KEEP, false)) b.addAction(0, "保留", action("keep"));
        if (intent.getBooleanExtra(EXTRA_REVERT, false)) b.addAction(0, "撤销", action("revert"));
        Notification n = b.build();
        int type = Build.VERSION.SDK_INT >= 34 ? ServiceInfo.FOREGROUND_SERVICE_TYPE_SHORT_SERVICE : 0;
        try {
            ServiceCompat.startForeground(this, Notices.ID_PENDING, n, type);
        } catch (RuntimeException e) {
            // 没有通知权限、或系统不让从这里开前台服务：事务照常由 App 计时，只是没有常驻通知
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    private PendingIntent action(String a) {
        Intent i = new Intent(this, TxActionReceiver.class).setAction(TxActionReceiver.ACTION).putExtra("action", a);
        return PendingIntent.getBroadcast(this, a.hashCode(), i, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    /** shortService 到时间（约 3 分钟）必须停，否则系统会让 App 崩溃 */
    @Override
    public void onTimeout(int startId) {
        stopSelf();
    }

    @Override
    public void onTimeout(int startId, int fgsType) {
        stopSelf();
    }

    @Override
    public IBinder onBind(Intent intent) { return null; }
}
