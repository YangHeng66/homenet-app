package app.homenet.control;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** 常驻通知上的“保留 / 撤销”按钮，转给页面里的事务层处理 */
public class TxActionReceiver extends BroadcastReceiver {
    static final String ACTION = "app.homenet.control.TX_ACTION";

    @Override
    public void onReceive(Context c, Intent intent) {
        String a = intent.getStringExtra("action");
        if (a == null) return;
        if (!HomeNetPlugin.emitTxAction(a)) {
            // 页面已经不在了（进程被系统回收后通知还没消失）：事务没法再处理，撤掉通知并说明
            PendingService.hide(c);
            Notices.post(c, 2, Notices.CH_RESULT, "这项改动已无法确认", "App 已经关闭。路由器的改动到点会自动恢复；F50 的改动下次打开 App 时会提示恢复");
        }
    }
}
