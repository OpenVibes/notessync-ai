package com.openvibes.notessync.data.sync

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import com.openvibes.notessync.NotesSyncApp

class SyncWorker(
    appContext: Context,
    workerParams: WorkerParameters,
) : CoroutineWorker(appContext, workerParams) {

    override suspend fun doWork(): Result {
        val app = applicationContext as? NotesSyncApp ?: return Result.failure()
        val session = app.container.sessionStore.currentState()
        if (!session.isLoggedIn || session.authExpired) {
            return Result.success()
        }

        return when (app.container.syncEngine.syncNow()) {
            is SyncResult.Success -> Result.success()
            is SyncResult.Offline -> Result.retry()
            is SyncResult.Error -> Result.success()
        }
    }

    companion object {
        const val PERIODIC_WORK_NAME = "notessync_periodic_sync"
        const val ONE_TIME_WORK_NAME = "notessync_expedited_sync"
    }
}
