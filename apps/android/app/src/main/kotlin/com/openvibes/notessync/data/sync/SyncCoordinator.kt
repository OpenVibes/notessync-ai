package com.openvibes.notessync.data.sync

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.concurrent.TimeUnit

class SyncCoordinator(
    private val context: Context,
    private val syncEngine: SyncEngine,
) : DefaultLifecycleObserver {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val workManager by lazy { WorkManager.getInstance(context) }

    private var debounceJob: Job? = null
    private var foregroundLoopJob: Job? = null
    private var networkCallbackRegistered = false

    fun start() {
        ProcessLifecycleOwner.get().lifecycle.addObserver(this)
        schedulePeriodicWork()
        registerConnectivityObserver()
        scope.launch {
            syncEngine.refreshStatusCounts()
        }
    }

    override fun onStart(owner: LifecycleOwner) {
        triggerSyncNow()
        foregroundLoopJob?.cancel()
        foregroundLoopJob = scope.launch {
            while (isActive) {
                delay(FOREGROUND_POLL_INTERVAL_MS)
                syncEngine.syncNow()
            }
        }
    }

    override fun onStop(owner: LifecycleOwner) {
        foregroundLoopJob?.cancel()
        foregroundLoopJob = null
    }

    fun triggerSyncNow() {
        scope.launch {
            syncEngine.syncNow()
        }
    }

    fun scheduleDebouncedEditSync() {
        scope.launch {
            syncEngine.refreshStatusCounts()
        }
        debounceJob?.cancel()
        debounceJob = scope.launch {
            delay(EDIT_DEBOUNCE_MS)
            val result = syncEngine.syncNow()
            if (result is SyncResult.Offline) {
                enqueueExpeditedWork()
            }
        }
    }

    fun enqueueExpeditedWork() {
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()

        val builder = OneTimeWorkRequestBuilder<SyncWorker>()
            .setConstraints(constraints)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 15, TimeUnit.SECONDS)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
        }

        workManager.enqueueUniqueWork(
            SyncWorker.ONE_TIME_WORK_NAME,
            ExistingWorkPolicy.REPLACE,
            builder.build(),
        )
    }

    private fun schedulePeriodicWork() {
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()

        val request = PeriodicWorkRequestBuilder<SyncWorker>(15, TimeUnit.MINUTES)
            .setConstraints(constraints)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()

        workManager.enqueueUniquePeriodicWork(
            SyncWorker.PERIODIC_WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            request,
        )
    }

    private fun registerConnectivityObserver() {
        if (networkCallbackRegistered) return
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        try {
            cm.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    scope.launch {
                        delay(400)
                        syncEngine.syncNow()
                    }
                }

                override fun onCapabilitiesChanged(
                    network: Network,
                    networkCapabilities: NetworkCapabilities,
                ) {
                    if (networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                        if (syncEngine.status.value is SyncStatus.Offline) {
                            triggerSyncNow()
                        }
                    }
                }
            })
            networkCallbackRegistered = true
        } catch (_: Exception) {
            // Best-effort network observer
        }
    }

    companion object {
        private const val EDIT_DEBOUNCE_MS = 2_000L
        private const val FOREGROUND_POLL_INTERVAL_MS = 60_000L
    }
}
