package com.openvibes.notessync

import android.app.Application
import com.openvibes.notessync.data.local.NotesDatabase
import com.openvibes.notessync.data.local.SessionStore
import com.openvibes.notessync.data.remote.ApiClient
import com.openvibes.notessync.data.repository.PageRepository
import com.openvibes.notessync.data.sync.RoomPageSyncStore
import com.openvibes.notessync.data.sync.SyncCoordinator
import com.openvibes.notessync.data.sync.SyncEngine

class AppContainer(application: Application) {
    val database: NotesDatabase by lazy { NotesDatabase.getInstance(application) }
    val sessionStore: SessionStore by lazy { SessionStore(application) }
    val apiClient: ApiClient by lazy { ApiClient(sessionStore) }
    val syncEngine: SyncEngine by lazy {
        SyncEngine(
            pageStore = RoomPageSyncStore(database),
            remoteApi = apiClient,
            metadataStore = sessionStore,
        )
    }
    val syncCoordinator: SyncCoordinator by lazy {
        SyncCoordinator(application, syncEngine)
    }
    val pageRepository: PageRepository by lazy {
        PageRepository(database, syncCoordinator)
    }
}

class NotesSyncApp : Application() {
    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
        container.syncCoordinator.start()
    }
}
