import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:app_links/app_links.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart' hide Translations;
import 'package:lemberfpsmonitor/lemberfpsmonitor.dart';
import 'package:lolisnatcher/src/data/settings/setting_key.dart';
import 'package:lolisnatcher/src/widgets/common/cancel_button.dart';
import 'package:lolisnatcher/src/widgets/common/confirm_button.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:talker_flutter/talker_flutter.dart';

import 'package:lolisnatcher/src/data/booru.dart';
import 'package:lolisnatcher/src/downloads/download_runtime.dart';
import 'package:lolisnatcher/src/data/theme_item.dart';
import 'package:lolisnatcher/src/handlers/local_auth_handler.dart';
import 'package:lolisnatcher/src/handlers/navigation_handler.dart';
import 'package:lolisnatcher/src/handlers/notify_handler.dart';
import 'package:lolisnatcher/src/handlers/search_handler.dart';
import 'package:lolisnatcher/src/handlers/secure_storage_handler.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/data/settings/settings_enum.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/snatch_handler.dart';
import 'package:lolisnatcher/src/handlers/tag_handler.dart';
import 'package:lolisnatcher/src/handlers/tag_filter_handler.dart';
import 'package:lolisnatcher/src/handlers/theme_handler.dart';
import 'package:lolisnatcher/src/handlers/viewer_handler.dart';
import 'package:lolisnatcher/src/pages/desktop_home_page.dart';
import 'package:lolisnatcher/src/pages/init_home_page.dart';
import 'package:lolisnatcher/src/pages/lockscreen_page.dart';
import 'package:lolisnatcher/src/pages/mobile_home_page.dart';
import 'package:lolisnatcher/src/pages/settings/booru_edit_page.dart';
import 'package:lolisnatcher/src/pages/settings/performance_page.dart';
import 'package:lolisnatcher/src/pages/settings/tags_filters_page.dart';
import 'package:lolisnatcher/src/pages/settings/language_page.dart';
import 'package:lolisnatcher/src/services/image_writer.dart';
import 'package:lolisnatcher/src/services/image_memory_manager.dart';
import 'package:lolisnatcher/src/services/backup_transfer/auto_backup_service.dart';
import 'package:lolisnatcher/src/services/get_perms.dart';
import 'package:lolisnatcher/src/services/backup_transfer/backup_restore_journal.dart';
import 'package:lolisnatcher/src/pages/settings/backup_recovery_failure_page.dart';
import 'package:lolisnatcher/src/services/share_staging.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';
import 'package:lolisnatcher/src/utils/logger.dart';
import 'package:lolisnatcher/src/widgets/common/settings_widgets.dart';
import 'package:lolisnatcher/src/widgets/root/dev_overlay.dart';
import 'package:lolisnatcher/src/widgets/root/theme_builder.dart';
import 'package:lolisnatcher/src/widgets/root/image_stats.dart';
import 'package:lolisnatcher/src/widgets/root/scroll_physics.dart';
import 'package:lolisnatcher/src/widgets/tags_filters/tag_filter_migration_sheet.dart';
import 'package:lolisnatcher/src/widgets/webview/webview_page.dart';

@pragma('vm:entry-point')
void downloadMain() => unawaited(runDownloadWorker());

Future<void> main() => _startApp();

Future<void> _startApp({bool retryingRecovery = false}) async {
  CustomWidgetsBinding.ensureInitialized();
  ImageMemoryManager.instance.initialize();

  if (Platform.isWindows || Platform.isLinux) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  Logger.Inst();
  try {
    // Android 10 and earlier keep config in shared storage. Permission must be
    // settled before checking for a journal, not after settings have been read.
    if (Platform.isAndroid && await ServiceHandler.getAndroidSDKVersion() <= 29 && !await getStoragePermission()) {
      throw const FileSystemException('Storage access is required to check restore recovery');
    }
    // Recovery must precede settings initialization, which tolerates other load errors.
    await BackupRestoreJournal(Directory(await ServiceHandler.getConfigDir())).recover();
  } catch (error, stack) {
    Logger.Inst().log(error, 'Main', 'backupRecovery', LogTypes.exception, s: stack);
    if (retryingRecovery) rethrow;
    await LocaleSettings.setLocale(AppLocaleExt.findDeviceLocale());
    runApp(
      TranslationProvider(
        child: BackupRecoveryApp(
          onRetry: () => _startApp(retryingRecovery: true),
          error: error,
        ),
      ),
    );
    return;
  }

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    final availableVersion = await WebViewEnvironment.getAvailableVersion();
    assert(
      availableVersion != null,
      'Failed to find an installed WebView2 Runtime or non-stable Microsoft Edge installation.',
    );

    webViewEnvironment = await WebViewEnvironment.create();
  }

  // load settings before first render to get theme data early
  NavigationHandler.register();
  ViewerHandler.register();
  SearchHandler.register();
  SnatchHandler.register();
  TagHandler.register();
  NotifyHandler.register();
  SecureStorageHandler.register();
  initSettingsEnumRegistry();
  await SettingsHandler.register().initialize();
  await TagFilterHandler.register().initialize();
  LocalAuthHandler.register();

  // load all locales data to enable loading any entry from any language (i.e. for handleFavDlsNameChange check or flags in About page)
  unawaited(LocaleSettings.instance.loadAllLocales());

  await ServiceHandler.setSystemUiVisibility(true);

  runApp(TranslationProvider(child: const MainApp()));
  unawaited(ShareStaging.cleanExpired());
}

class MainApp extends StatefulWidget {
  const MainApp({super.key});

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> with WidgetsBindingObserver {
  final SettingsHandler settingsHandler = SettingsHandler.instance;
  final SearchHandler searchHandler = SearchHandler.instance;
  final SnatchHandler snatchHandler = SnatchHandler.instance;
  final NavigationHandler navigationHandler = NavigationHandler.instance;
  final TagHandler tagHandler = TagHandler.instance;
  final NotifyHandler notifyHandler = NotifyHandler.instance;
  final LocalAuthHandler localAuthHandler = LocalAuthHandler.instance;
  OverlayScreen? overlayScreen;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(handleGlobalKeyEvent);
    initHandlers();
  }

  Future<void> initHandlers() async {
    var migratedLegacyFilterCount = 0;
    searchHandler.setRootRestate(updateState);
    settingsHandler.alice.setNavigatorKey(navigationHandler.navigatorKey);
    await settingsHandler.postInit(() async {
      migratedLegacyFilterCount = await TagFilterHandler.instance.importLegacy();
      settingsHandler.postInitMessage.value = loc.init.loadingTags;
      // should init earlier than tabs so tags color properly on first render of search box
      await tagHandler.initialize();
      settingsHandler.postInitMessage.value = loc.init.restoringTabs;
      await searchHandler.restoreTabs();
    });
    try {
      await snatchHandler.initialize();
    } catch (_) {
      snatchHandler.status.value = 'storage';
      snatchHandler.attention.value = 1;
    }

    if (migratedLegacyFilterCount > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_showLegacyFilterMigrationNotice(migratedLegacyFilterCount));
      });
    }

    if (mounted && settingsHandler.isPostInit.value && searchHandler.canBackup.value) {
      unawaited(AutoBackupService().runIfDueSafely());
    }

    SX.isDebug.state.effectiveNotifier.addListener(devOverlayListener);
  }

  Future<void> _showLegacyFilterMigrationNotice(int migratedRuleCount) async {
    final navigatorContext = navigationHandler.navigatorKey.currentContext;
    if (!mounted || navigatorContext == null) return;

    final openFilters = await showTagFilterMigrationSheet(
      context: navigatorContext,
      migratedRuleCount: migratedRuleCount,
    );
    final currentContext = navigationHandler.navigatorKey.currentContext;
    if (openFilters != true || !mounted || currentContext == null || !currentContext.mounted) return;

    await SettingsPageOpen(
      context: currentContext,
      page: (_) => const TagsFiltersPage(),
    ).open();
  }

  void registerGlobalOverlay(BuildContext context) {
    if (overlayScreen?.context.mounted == false) {
      overlayScreen = null;
    }
    if (overlayScreen == null) {
      overlayScreen = OverlayScreen.of(context);
      createOverlays();
      removeOverlays();
    }
  }

  void createOverlays() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (SX.isDebug.value) {
        overlayScreen?.insert(const DevOverlayContent(), 'devOverlay');
      }
    });
  }

  void removeOverlays() {
    if (!SX.isDebug.value) {
      overlayScreen?.remove('devOverlay');
    }
  }

  void devOverlayListener() {
    createOverlays();
    removeOverlays();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(handleGlobalKeyEvent);
    SX.isDebug.state.effectiveNotifier.removeListener(devOverlayListener);
    NotifyHandler.unregister();
    NavigationHandler.unregister();
    ViewerHandler.unregister();
    SnatchHandler.unregister();
    SearchHandler.unregister();
    TagHandler.unregister();
    LocalAuthHandler.unregister();
    SecureStorageHandler.unregister();
    unawaited(TagFilterHandler.unregister());
    SettingsHandler.unregister();
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (locales != null && SX.locale.value == null) {
      unawaited(settingsHandler.setLocale(null));
    }
  }

  void updateState() {
    setState(() {});
  }

  void resetDesktopWindow() {
    if (Platform.isWindows || Platform.isLinux) {
      unawaited(
        const MethodChannel('lolisnatcher/window').invokeMethod<void>('reset'),
      );
    }
  }

  bool handleGlobalKeyEvent(KeyEvent event) {
    final bool isZeroKey =
        event.physicalKey == PhysicalKeyboardKey.digit0 || event.physicalKey == PhysicalKeyboardKey.numpad0;
    if (event is! KeyDownEvent || !isZeroKey || !HardwareKeyboard.instance.isControlPressed) {
      return false;
    }

    resetDesktopWindow();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return DebouncedListenableBuilder(
      immediateListenables: [
        SX.theme.state.effectiveNotifier,
        SX.themeMode.state.effectiveNotifier,
        SX.useDynamicColor.state.effectiveNotifier,
        SX.isAmoled.state.effectiveNotifier,
        SX.fontFamily.state.effectiveNotifier,
      ],
      debouncedListenables: [
        SX.customPrimaryColor.state.effectiveNotifier,
        SX.customAccentColor.state.effectiveNotifier,
      ],
      builder: (context, _) {
        final ThemeItem theme = SX.theme.value.name == 'Custom'
            ? ThemeItem(
                name: 'Custom',
                primary: SX.customPrimaryColor.value,
                accent: SX.customAccentColor.value,
              )
            : SX.theme.value;
        final ThemeMode themeMode = SX.themeMode.value;
        final bool useDynamicColor = SX.useDynamicColor.value;
        final bool isAmoled = SX.isAmoled.value;
        final String fontFamily = SX.fontFamily.value;

        final ThemeHandler themeHandler = ThemeHandler(
          theme: theme,
          themeMode: themeMode,
          isAmoled: isAmoled,
          fontFamily: fontFamily,
          context: context,
        );

        return DebuggingWidgets(
          child: DynamicColorBuilder(
            builder: (lightDynamic, darkDynamic) {
              themeHandler.setDynamicColors(
                useDynamicColor ? lightDynamic : null,
                useDynamicColor ? darkDynamic : null,
              );

              return ValueListenableBuilder(
                valueListenable: SX.showPerf.state.effectiveNotifier,
                builder: (context, showPerf, _) {
                  return MaterialApp(
                    title: SX.appAlias.value.locName,
                    debugShowCheckedModeBanner: false,
                    showPerformanceOverlay: showPerf,
                    scrollBehavior: const CustomScrollBehavior(),
                    theme: themeHandler.lightTheme(),
                    darkTheme: themeHandler.darkTheme(),
                    themeMode: themeMode,
                    navigatorKey: navigationHandler.navigatorKey,
                    navigatorObservers: [
                      navigationHandler.routeObserver,
                      TalkerRouteObserver(Logger.talker),
                    ],
                    home: const Home(),
                    locale: TranslationProvider.of(context).flutterLocale,
                    supportedLocales: AppLocaleExt.supportedLocales,
                    localizationsDelegates: GlobalMaterialLocalizations.delegates,
                    builder: (_, child) => ValueListenableBuilder(
                      valueListenable: settingsHandler.backupRecoveryRetry,
                      builder: (_, retry, content) =>
                          retry == null ? content! : BackupRecoveryFailurePage(onRetry: retry),
                      child: Stack(
                        children: [
                          Overlay(
                            initialEntries: [
                              OverlayEntry(
                                builder: (context) {
                                  registerGlobalOverlay(context);

                                  return child ?? const SizedBox.shrink();
                                },
                              ),
                            ],
                          ),
                          // Blur overlay
                          Overlay(
                            initialEntries: [
                              OverlayEntry(
                                builder: (_) => AppLifecycleOverlay(
                                  shouldOverlay: SX.blurOnLeave.value,
                                ),
                              ),
                            ],
                          ),
                          // Lock screen overlay
                          Overlay(
                            initialEntries: [
                              OverlayEntry(
                                builder: (_) => const LockScreenPage(),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        );
      },
    );
  }
}

class DebuggingWidgets extends StatefulWidget {
  const DebuggingWidgets({
    required this.child,
    super.key,
  });

  final Widget child;

  @override
  State<DebuggingWidgets> createState() => _DebuggingWidgetsState();
}

class _DebuggingWidgetsState extends State<DebuggingWidgets> with WidgetsBindingObserver {
  final ValueNotifier<int> maxFps = ValueNotifier(60);
  late final ValueNotifier<bool> useSystemRefreshRate = SX.useSystemRefreshRate.state.effectiveNotifier;
  Future<void> refreshRateUpdate = Future<void>.value();

  @override
  void initState() {
    super.initState();

    useSystemRefreshRate.addListener(setMaxFPS);
    setMaxFPS();
    getDeviceInfo();
  }

  @override
  void dispose() {
    useSystemRefreshRate.removeListener(setMaxFPS);
    maxFps.dispose();
    super.dispose();
  }

  void setMaxFPS() {
    // Serialize changes so a pending high-rate request cannot overwrite a
    // newer switch to system control.
    refreshRateUpdate = refreshRateUpdate.then((_) async {
      if (!mounted || !Platform.isAndroid) return;

      try {
        final systemControlled = useSystemRefreshRate.value;
        final before = await FlutterDisplayMode.active;
        if (!mounted) return;

        if (systemControlled) {
          // Clear our preferredDisplayModeId so vendor tools can choose a mode
          // beyond those exposed to the app, such as OnePlus's 165 Hz mode.
          await FlutterDisplayMode.setPreferredMode(DisplayMode.auto);
        } else {
          await FlutterDisplayMode.setHighRefreshRate();
        }

        final currentMode = await FlutterDisplayMode.active;
        final preferredMode = await FlutterDisplayMode.preferred;
        final supportedModes = await FlutterDisplayMode.supported;
        if (!mounted) return;

        if (currentMode.refreshRate > maxFps.value) {
          maxFps.value = currentMode.refreshRate.round();
        }
        // Switching modes is asynchronous; this snapshot is not confirmation
        // that the display has already reached the requested refresh rate.
        Logger.Inst().log(
          'Display mode: systemControlled=$systemControlled, before=$before, '
              'preferred=$preferredMode, activeSnapshot=$currentMode, supported=$supportedModes',
          'MainApp',
          'setMaxFPS',
          null,
        );
      } catch (e, s) {
        Logger.Inst().log(e, 'MainApp', 'setMaxFPS', LogTypes.exception, s: s);
      }
    });
  }

  Future<void> getDeviceInfo() async {
    try {
      if (Platform.isAndroid) {
        final deviceInfo = await DeviceInfoPlugin().androidInfo;
        final version = deviceInfo.version;
        Logger.Inst().log(
          {
            'name': deviceInfo.name,
            'manufacturer': deviceInfo.manufacturer,
            'brand': deviceInfo.brand,
            'model': deviceInfo.model,
            'device': deviceInfo.device,
            'product': deviceInfo.product,
            'board': deviceInfo.board,
            'hardware': deviceInfo.hardware,
            'supportedAbis': deviceInfo.supportedAbis,
            'version': {
              'baseOS': version.baseOS,
              'sdkInt': version.sdkInt,
              'release': version.release,
              'codename': version.codename,
              'incremental': version.incremental,
              'previewSdkInt': version.previewSdkInt,
              'securityPatch': version.securityPatch,
            },
            'isLowRamDevice': deviceInfo.isLowRamDevice,
            'freeDiskSize': deviceInfo.freeDiskSize,
            'totalDiskSize': deviceInfo.totalDiskSize,
            'physicalRamSize': deviceInfo.physicalRamSize,
            'availableRamSize': deviceInfo.availableRamSize,
          }.toString(),
          'MainApp',
          'getDeviceInfo',
          null,
        );
      }
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        'MainApp',
        'getDeviceInfo',
        null,
        s: s,
      );
    }
  }

  @override
  void didChangeMetrics() {
    setMaxFPS();
    super.didChangeMetrics();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: maxFps,
      builder: (context, maxFps, child) {
        return ValueListenableBuilder(
          valueListenable: SX.showFps.state.effectiveNotifier,
          builder: (context, showFps, child) => !showFps
              ? child!
              : FPSMonitor(
                  showFPSChart: SX.showFps.value,
                  maxFPS: maxFps,
                  onFPSChanged: (_) {},
                  showText: true,
                  sampleTime: .2,
                  totalTime: 10,
                  align: Alignment.bottomLeft,
                  child: child,
                ),
          child: child,
        );
      },
      child: ValueListenableBuilder(
        valueListenable: SX.showImageStats.state.effectiveNotifier,
        builder: (context, showImageStats, _) => !showImageStats
            ? widget.child
            : ImageStats(
                isEnabled: SX.showImageStats.value,
                align: Alignment.centerLeft,
                child: widget.child,
              ),
      ),
    );
  }
}

class Home extends StatefulWidget {
  const Home({super.key});

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  static const MethodChannel _androidCrashChannel = MethodChannel('com.noaisu.loliSnatcher/services');

  final SettingsHandler settingsHandler = SettingsHandler.instance;
  final SearchHandler searchHandler = SearchHandler.instance;
  final TagHandler tagHandler = TagHandler.instance;
  final LocalAuthHandler localAuthHandler = LocalAuthHandler.instance;
  final AutoBackupService autoBackupService = AutoBackupService();

  Timer? backupTimer;
  Timer? tabBackupDebounceTimer;
  Timer? cacheStaleTimer;
  Timer? dbCleanupTimer;
  ImageWriter imageWriter = ImageWriter();

  AppLinks? appLinks;
  StreamSubscription<Uri>? appLinksSubscription;

  bool initedDeepLinks = false;
  bool tabBackupRunning = false;
  bool tabBackupDirty = false;

  @override
  void initState() {
    super.initState();

    searchHandler.tabs.addListener(backupTabsAndTags);
    searchHandler.index.addListener(backupTabsAndTags);
    searchHandler.currentScrollPage.addListener(backupTabsAndTags);

    backupTimer = Timer.periodic(const Duration(seconds: kDebugMode ? 5 : 30), (_) {
      backupTabsAndTags();
    });

    clearCache();
    cacheStaleTimer = Timer.periodic(const Duration(minutes: 5), (timer) {
      clearCache();
    });

    dbCleanupTimer = Timer(
      const Duration(minutes: kDebugMode ? 1 : 20),
      // happens only once N minutes after start, to avoid long db lockup during early work
      () {
        if (searchHandler.canBackup.value) {
          settingsHandler.dbHandler.tagsCleanup();
        }
      },
    );

    // consider app launch as return to the app
    WidgetsBinding.instance.addObserver(this);
    localAuthHandler.onReturn();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_offerPerformanceSettingsAfterCrash());
    });
  }

  Future<void> _offerPerformanceSettingsAfterCrash() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final didCrash = await _androidCrashChannel.invokeMethod<bool>('consumePreviousCrash') ?? false;
      if (!didCrash || !mounted) {
        return;
      }

      final openSettings = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(dialogContext.loc.settings.performance.crashDetectedTitle),
          content: Text(dialogContext.loc.settings.performance.crashDetectedMessage),
          actions: [
            CancelButton(
              returnData: false,
              withIcon: true,
              label: dialogContext.loc.later,
            ),
            ConfirmButton(
              withIcon: true,
              label: dialogContext.loc.settings.performance.openPerformanceSettings,
            ),
          ],
        ),
      );

      if (openSettings == true && mounted) {
        await SettingsPageOpen(
          context: context,
          page: (_) => const PerformancePage(),
        ).open();
      }
    } on PlatformException catch (error, stack) {
      Logger.Inst().log(
        error,
        'Home',
        '_offerPerformanceSettingsAfterCrash',
        LogTypes.exception,
        s: stack,
      );
    }
  }

  Future<void> clearCache() async {
    await imageWriter.cleanupCache();
  }

  void backupTabsAndTags() {
    tabBackupDirty = true;
    if (tabBackupRunning) {
      return;
    }

    tabBackupDebounceTimer?.cancel();
    tabBackupDebounceTimer = Timer(const Duration(milliseconds: 200), () {
      tabBackupDebounceTimer = null;
      unawaited(flushTabsAndTagsBackup());
    });
  }

  Future<void> flushTabsAndTagsBackup() async {
    if (tabBackupRunning) {
      return;
    }

    tabBackupRunning = true;
    try {
      while (tabBackupDirty) {
        tabBackupDirty = false;
        Logger.Inst().log(
          'Backing up tabs and tags at ${DateTime.now().toIso8601String()}',
          'MainApp',
          'flushTabsAndTagsBackup',
          null,
        );
        await searchHandler.backupTabs();
        if (searchHandler.canBackup.value && !tagHandler.tagSaveActive) {
          await tagHandler.saveTags();
        }
      }
    } finally {
      tabBackupRunning = false;
      if (tabBackupDirty) {
        backupTabsAndTags();
      }
    }
  }

  Future<void> initDeepLinks() async {
    if (initedDeepLinks) {
      return;
    }
    initedDeepLinks = true;

    if (PlatformExt.isMobile) {
      appLinks = AppLinks();

      final Uri? initialLink = await appLinks!.getInitialLink();
      if (initialLink != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          openAppLink(initialLink.toString());
        });
      }

      appLinksSubscription = appLinks!.uriLinkStream.listen((uri) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          openAppLink(uri.toString());
        });
      });
    }
  }

  Future<void> openAppLink(String url) async {
    Logger.Inst().log(url, 'AppLinks', 'openAppLink', LogTypes.settingsLoad);

    if (url.contains('loli.snatcher')) {
      final Booru booru = Booru.fromLink(url);
      if (booru.name != null && booru.name!.isNotEmpty && booru.type!.isSaveable) {
        if (settingsHandler.booruList.indexWhere((b) => b.name == booru.name) != -1) {
          // Rename config if its already in the list
          booru.name = '${booru.name!} (duplicate)';
        }
        await SettingsPageOpen(
          context: context,
          page: (_) => BooruEdit.add(initialBooru: booru),
        ).open();
      }
    }
  }

  @override
  void dispose() {
    searchHandler.tabs.removeListener(backupTabsAndTags);
    searchHandler.index.removeListener(backupTabsAndTags);
    searchHandler.currentScrollPage.removeListener(backupTabsAndTags);
    tabBackupDebounceTimer?.cancel();
    backupTimer?.cancel();
    cacheStaleTimer?.cancel();
    dbCleanupTimer?.cancel();
    appLinksSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
        if (state != AppLifecycleState.inactive) {
          // Let focused editors publish their drafts before draining saves.
          unawaited(
            Future<void>.microtask(settingsHandler.flushPendingSettingsSaves).catchError(
              (Object error, StackTrace stackTrace) {
                Logger.Inst().log(error, 'MainApp', 'flushSettingsOnLeave', LogTypes.settingsError, s: stackTrace);
              },
            ),
          );
          unawaited(
            searchHandler.backupTabs().catchError((Object error, StackTrace stackTrace) {
              Logger.Inst().log(error, 'MainApp', 'backupTabsOnLeave', LogTypes.exception, s: stackTrace);
            }),
          );
        }
        // record time when user left the app
        localAuthHandler.onLeave();
        break;
      case AppLifecycleState.resumed:
        // check if app needs to be locked when user returns to the app
        localAuthHandler.onReturn();
        TagFilterHandler.instance.handleAppResumed();
        // The launch check runs after restoration; early resumes must not compete with it.
        if (settingsHandler.isPostInit.value && searchHandler.canBackup.value) {
          unawaited(autoBackupService.runIfDueSafely());
        }
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (PlatformExt.isMobile) {
      ServiceHandler.setSystemUiVisibility(true);

      // force landscape orientation if enabled desktop mode on mobile device
      if (SX.appMode.value.isDesktop) {
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeRight,
          DeviceOrientation.landscapeLeft,
        ]);
      } else {
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    }

    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Obx(() {
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          child: Builder(
            key: ValueKey(
              'init:${settingsHandler.isPostInit.value}-mobile:${SX.appMode.value.isMobile}',
            ),
            builder: (context) {
              if (settingsHandler.isPostInit.value == false) {
                return const InitHomePage();
              }

              initDeepLinks();

              if (SX.appMode.value.isMobile) {
                return const MobileHome();
              } else {
                return const DesktopHome();
              }
            },
          ),
        );
      }),
    );
  }
}

class AppLifecycleOverlay extends StatefulWidget {
  const AppLifecycleOverlay({
    this.shouldOverlay = true,
    this.useBlur = true,
    this.child,
    super.key,
  });

  final bool shouldOverlay;
  final bool useBlur;
  final Widget? child;

  @override
  State<AppLifecycleOverlay> createState() => _AppLifecycleOverlayState();
}

class _AppLifecycleOverlayState extends State<AppLifecycleOverlay> with WidgetsBindingObserver {
  bool _shouldOverlay = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    setState(() {
      _shouldOverlay =
          widget.shouldOverlay &&
          AppLifecycleState.values.where((s) => s != AppLifecycleState.resumed).any((s) => state == s);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_shouldOverlay) {
      if (widget.useBlur) {
        return BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
          child: Container(
            height: MediaQuery.sizeOf(context).height,
            width: MediaQuery.sizeOf(context).width,
            color: Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.5),
            child: widget.child,
          ),
        );
      }

      return widget.child ?? const SizedBox.shrink();
    }

    return const SizedBox.shrink();
  }
}
