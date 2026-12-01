package com.openvibes.notessync

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.PermanentNavigationDrawer
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.openvibes.notessync.data.local.PageEntity
import com.openvibes.notessync.data.repository.PageTreeHelper
import com.openvibes.notessync.ui.components.SidebarDrawerContent
import com.openvibes.notessync.ui.screens.ai.AskAiScreen
import com.openvibes.notessync.ui.screens.ai.AskAiViewModel
import com.openvibes.notessync.ui.screens.auth.LoginScreen
import com.openvibes.notessync.ui.screens.auth.LoginViewModel
import com.openvibes.notessync.ui.screens.editor.EditorScreen
import com.openvibes.notessync.ui.screens.editor.EditorViewModel
import com.openvibes.notessync.ui.screens.home.HomeScreen
import com.openvibes.notessync.ui.screens.search.SearchScreen
import com.openvibes.notessync.ui.screens.search.SearchViewModel
import com.openvibes.notessync.ui.screens.settings.SettingsScreen
import com.openvibes.notessync.ui.screens.settings.SettingsViewModel
import com.openvibes.notessync.ui.screens.trash.TrashScreen
import com.openvibes.notessync.ui.theme.NotesSyncTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val container = (application as NotesSyncApp).container

        setContent {
            NotesSyncTheme {
                NotesSyncRoot(container = container)
            }
        }
    }
}

@Composable
private fun NotesSyncRoot(container: AppContainer) {
    val session by container.sessionStore.stateFlow.collectAsStateWithLifecycle(initialValue = null)
    val currentSession = session
    if (currentSession == null) {
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            CircularProgressIndicator()
        }
        return
    }

    val navController = rememberNavController()
    val startDestination = remember(currentSession.isLoggedIn) {
        if (currentSession.isLoggedIn) "workspace" else "login"
    }

    NavHost(
        navController = navController,
        startDestination = startDestination,
    ) {
        composable("login") {
            val vm: LoginViewModel = viewModel(factory = LoginViewModel.Factory(container))
            LoginScreen(
                viewModel = vm,
                onAuthenticated = {
                    navController.navigate("workspace") {
                        popUpTo("login") { inclusive = true }
                    }
                },
            )
        }

        composable("workspace") {
            WorkspaceShell(
                container = container,
                username = currentSession.username,
                authExpired = currentSession.authExpired,
                onRequireLogin = {
                    navController.navigate("login") {
                        popUpTo("workspace") { inclusive = true }
                    }
                },
            )
        }
    }
}

@Composable
private fun WorkspaceShell(
    container: AppContainer,
    username: String?,
    authExpired: Boolean,
    onRequireLogin: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val innerNav = rememberNavController()
    val drawerState = rememberDrawerState(initialValue = DrawerValue.Closed)

    val allNonPurged by container.pageRepository.observeAllNonPurged()
        .collectAsStateWithLifecycle(initialValue = emptyList())
    val activePages = remember(allNonPurged) { PageTreeHelper.activePages(allNonPurged) }
    val trashedPages = remember(allNonPurged) { PageTreeHelper.trashedPages(allNonPurged) }
    val syncStatus by container.syncEngine.status.collectAsStateWithLifecycle()

    val navBackStack by innerNav.currentBackStackEntryAsState()
    val currentRoute = navBackStack?.destination?.route ?: "home"
    val selectedPageId = navBackStack?.arguments?.getString("pageId")

    val screenWidthDp = LocalConfiguration.current.screenWidthDp
    val isExpandedTablet = screenWidthDp >= 840
    val showDrawerButton = !isExpandedTablet

    LaunchedEffect(Unit) {
        container.syncCoordinator.triggerSyncNow()
    }

    fun closeDrawerIfNeeded() {
        if (!isExpandedTablet) {
            scope.launch { drawerState.close() }
        }
    }

    fun openPage(pageId: String) {
        closeDrawerIfNeeded()
        innerNav.navigate("editor/$pageId") {
            launchSingleTop = true
        }
    }

    fun createAndOpenPage(parentId: String?) {
        closeDrawerIfNeeded()
        scope.launch {
            val created = container.pageRepository.createPage(parentId = parentId)
            innerNav.navigate("editor/${created.id}") {
                launchSingleTop = true
            }
        }
    }

    val drawerContent: @Composable () -> Unit = {
        SidebarDrawerContent(
            username = username,
            activePages = activePages,
            trashedCount = trashedPages.size,
            selectedPageId = if (currentRoute.startsWith("editor")) selectedPageId else null,
            currentRoute = currentRoute,
            syncStatus = syncStatus,
            onNavigateHome = {
                closeDrawerIfNeeded()
                innerNav.navigate("home") {
                    popUpTo("home") { inclusive = false }
                    launchSingleTop = true
                }
            },
            onNavigateSearch = {
                closeDrawerIfNeeded()
                innerNav.navigate("search") { launchSingleTop = true }
            },
            onNavigateAskAi = {
                closeDrawerIfNeeded()
                innerNav.navigate("ask_ai") { launchSingleTop = true }
            },
            onNavigateTrash = {
                closeDrawerIfNeeded()
                innerNav.navigate("trash") { launchSingleTop = true }
            },
            onNavigateSettings = {
                closeDrawerIfNeeded()
                innerNav.navigate("settings") { launchSingleTop = true }
            },
            onOpenPage = ::openPage,
            onCreatePage = ::createAndOpenPage,
            onRenamePage = { id, newTitle ->
                scope.launch { container.pageRepository.renamePage(id, newTitle) }
            },
            onChangeIcon = { id, icon ->
                scope.launch { container.pageRepository.setIcon(id, icon) }
            },
            onToggleFavorite = { id ->
                scope.launch { container.pageRepository.toggleFavorite(id) }
            },
            onMovePage = { id, newParentId ->
                scope.launch { container.pageRepository.movePage(id, newParentId) }
            },
            onMoveToTrash = { id ->
                scope.launch {
                    val hiddenIds = PageTreeHelper.collectSubtreeIds(allNonPurged, id)
                    container.pageRepository.moveToTrash(id)
                    if (selectedPageId != null && selectedPageId in hiddenIds) {
                        innerNav.popBackStack("home", inclusive = false)
                    }
                }
            },
            onSyncNow = { container.syncCoordinator.triggerSyncNow() },
        )
    }

    val hostContent: @Composable () -> Unit = {
        WorkspaceNavHost(
            innerNav = innerNav,
            container = container,
            activePages = activePages,
            trashedPages = trashedPages,
            syncStatus = syncStatus,
            authExpired = authExpired,
            showDrawerButton = showDrawerButton,
            onOpenDrawer = { scope.launch { drawerState.open() } },
            onOpenPage = ::openPage,
            onCreatePage = { createAndOpenPage(null) },
            onRequireLogin = onRequireLogin,
        )
    }

    if (isExpandedTablet) {
        PermanentNavigationDrawer(
            drawerContent = drawerContent,
            content = hostContent,
        )
    } else {
        ModalNavigationDrawer(
            drawerState = drawerState,
            drawerContent = drawerContent,
            content = hostContent,
        )
        // Registered after the NavHost inside the drawer content, so it takes precedence over it:
        // Back closes an open drawer before it navigates back.
        BackHandler(enabled = drawerState.isOpen) {
            scope.launch { drawerState.close() }
        }
    }
}

@Composable
private fun WorkspaceNavHost(
    innerNav: androidx.navigation.NavHostController,
    container: AppContainer,
    activePages: List<PageEntity>,
    trashedPages: List<PageEntity>,
    syncStatus: com.openvibes.notessync.data.sync.SyncStatus,
    authExpired: Boolean,
    showDrawerButton: Boolean,
    onOpenDrawer: () -> Unit,
    onOpenPage: (String) -> Unit,
    onCreatePage: () -> Unit,
    onRequireLogin: () -> Unit,
) {
    val scope = rememberCoroutineScope()

    NavHost(
        navController = innerNav,
        startDestination = "home",
    ) {
        composable("home") {
            HomeScreen(
                activePages = activePages,
                syncStatus = syncStatus,
                authExpired = authExpired,
                showDrawerButton = showDrawerButton,
                onOpenDrawer = onOpenDrawer,
                onOpenSearch = { innerNav.navigate("search") },
                onOpenAskAi = { innerNav.navigate("ask_ai") },
                onCreatePage = onCreatePage,
                onOpenPage = onOpenPage,
                onSyncNow = { container.syncCoordinator.triggerSyncNow() },
                onReSignIn = onRequireLogin,
            )
        }

        composable(
            route = "editor/{pageId}",
            arguments = listOf(navArgument("pageId") { type = NavType.StringType }),
        ) { backStackEntry ->
            val pageId = backStackEntry.arguments?.getString("pageId").orEmpty()
            val vm: EditorViewModel = viewModel(
                key = "editor-$pageId",
                factory = EditorViewModel.Factory(pageId, container),
            )
            EditorScreen(
                viewModel = vm,
                showDrawerButton = showDrawerButton,
                onOpenDrawer = onOpenDrawer,
                onNavigateBack = { innerNav.popBackStack() },
                onOpenPage = onOpenPage,
                onOpenAskAiForPage = { pid -> innerNav.navigate("ask_ai?pageId=$pid") },
            )
        }

        composable("search") {
            val vm: SearchViewModel = viewModel(factory = SearchViewModel.Factory(container))
            SearchScreen(
                viewModel = vm,
                showDrawerButton = showDrawerButton,
                onOpenDrawer = onOpenDrawer,
                onNavigateBack = { innerNav.popBackStack() },
                onOpenPage = onOpenPage,
            )
        }

        composable(
            route = "ask_ai?pageId={pageId}",
            arguments = listOf(
                navArgument("pageId") {
                    type = NavType.StringType
                    nullable = true
                    defaultValue = null
                }
            ),
        ) { backStackEntry ->
            val scopedId = backStackEntry.arguments?.getString("pageId")
            val vm: AskAiViewModel = viewModel(
                key = "ask_ai-${scopedId ?: "all"}",
                factory = AskAiViewModel.Factory(scopedId, container),
            )
            AskAiScreen(
                viewModel = vm,
                showDrawerButton = showDrawerButton,
                onOpenDrawer = onOpenDrawer,
                onNavigateBack = { innerNav.popBackStack() },
                onOpenPage = onOpenPage,
            )
        }

        composable("trash") {
            TrashScreen(
                trashedPages = trashedPages,
                showDrawerButton = showDrawerButton,
                onOpenDrawer = onOpenDrawer,
                onNavigateBack = { innerNav.popBackStack() },
                onRestore = { id -> scope.launch { container.pageRepository.restoreFromTrash(id) } },
                onPurge = { id -> scope.launch { container.pageRepository.purgePage(id) } },
                onEmptyTrash = { scope.launch { container.pageRepository.emptyTrash() } },
            )
        }

        composable("settings") {
            val vm: SettingsViewModel = viewModel(factory = SettingsViewModel.Factory(container))
            SettingsScreen(
                viewModel = vm,
                showDrawerButton = showDrawerButton,
                onOpenDrawer = onOpenDrawer,
                onNavigateBack = { innerNav.popBackStack() },
                onLoggedOut = onRequireLogin,
            )
        }
    }
}
