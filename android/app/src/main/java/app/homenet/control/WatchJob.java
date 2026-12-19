package app.homenet.control;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;

/**
 * 后台定期检查。用系统自带的 JobScheduler（不引入 WorkManager），周期最短 15 分钟；
 * setPersisted 让它在重启后继续（需要 RECEIVE_BOOT_COMPLETED）。省电模式下系统可能推迟。
 */
public class WatchJob extends JobService {
    static final int JOB_ID = 4201;
    private static final long PERIOD = 15 * 60 * 1000L;

    static void schedule(Context c) {
        JobScheduler js = c.getSystemService(JobScheduler.class);
        JobInfo job = new JobInfo.Builder(JOB_ID, new ComponentName(c, WatchJob.class))
            .setPeriodic(PERIOD)
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setPersisted(true)
            .build();
        js.schedule(job);
    }

    static void cancel(Context c) {
        c.getSystemService(JobScheduler.class).cancel(JOB_ID);
    }

    static boolean scheduled(Context c) {
        return c.getSystemService(JobScheduler.class).getPendingJob(JOB_ID) != null;
    }

    @Override
    public boolean onStartJob(JobParameters params) {
        new Thread(() -> {
            WatchRunner.run(getApplicationContext());
            jobFinished(params, false);
        }, "homenet-watch").start();
        return true;
    }

    @Override
    public boolean onStopJob(JobParameters params) {
        return false;
    }
}
