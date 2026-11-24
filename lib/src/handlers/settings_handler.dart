import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:alice_lightweight/alice.dart';
import 'package:alice_lightweight/helper/alice_save_helper.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:get/get.dart';
import 'package:get_it/get_it.dart';
import 'package:path/path.dart' as p;
import 'package:lolisnatcher/src/pages/settings/language_page.dart';
import 'package:url_launcher/url_launcher_string.dart';

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/downloads/download_configuration.dart' show downloadPlatform;
import 'package:lolisnatcher/src/boorus/booru_type.dart';
import 'package:lolisnatcher/src/data/booru.dart';
import 'package:lolisnatcher/src/data/constants.dart';
import 'package:lolisnatcher/src/data/settings/app_mode.dart';
import 'package:lolisnatcher/src/data/settings/video_backend_mode.dart';
import 'package:lolisnatcher/src/data/tag.dart';
import 'package:lolisnatcher/src/data/update_info.dart';
import 'package:lolisnatcher/src/handlers/database_handler.dart';
import 'package:lolisnatcher/src/handlers/navigation_handler.dart';
import 'package:lolisnatcher/src/handlers/search_handler.dart';
import 'package:lolisnatcher/src/handlers/secure_storage_handler.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/services/get_perms.dart';
import 'package:lolisnatcher/src/services/backup_transfer/auto_backup_service.dart';
import 'package:lolisnatcher/src/services/saf_file_cache.dart';
import 'package:lolisnatcher/src/utils/clipboard.dart';
import 'package:lolisnatcher/src/utils/content_policy.dart';
import 'package:lolisnatcher/src/utils/dio_network.dart';
import 'package:lolisnatcher/src/utils/http_overrides.dart';
import 'package:lolisnatcher/src/utils/logger.dart';
import 'package:lolisnatcher/src/utils/tools.dart';
import 'package:lolisnatcher/src/utils/request_scope.dart';
import 'package:lolisnatcher/src/widgets/common/flash_elements.dart';
import 'package:lolisnatcher/src/data/settings/all_settings.dart';
import 'package:lolisnatcher/src/data/settings/setting_key.dart';
import 'package:lolisnatcher/src/data/settings/setting_state.dart';
import 'package:lolisnatcher/src/data/settings/settings_registry.dart';
import 'package:lolisnatcher/src/widgets/common/settings_widgets.dart';
import 'package:lolisnatcher/src/widgets/video/media_kit_video_player.dart';

// exporting localization here to avoid import repetition, since we use settingsHandler in a lot of places anyway
export 'package:lolisnatcher/gen/strings.g.dart';

/// This class is used loading from and writing settings to files
class SettingsHandler {
  SettingsHandler({bool background = false}) {
    if (!background) setSettingsSaveScheduler(scheduleSettingsSave);
  }

  static SettingsHandler get instance =>
      RequestScope.current?.settings as SettingsHandler? ?? GetIt.instance<SettingsHandler>();

  static SettingsHandler register() {
    if (!GetIt.instance.isRegistered<SettingsHandler>()) {
      GetIt.instance.registerSingleton(SettingsHandler());
    }
    return instance;
  }

  static void unregister() {
    if (GetIt.instance.isRegistered<SettingsHandler>()) {
      instance.dispose();
      GetIt.instance.unregister<SettingsHandler>();
    }
  }

  DBHandler dbHandler = DBHandler();
  VoidCallback? onDownloadConfigurationChanged;

  late Alice alice;

  // service vars
  final RxBool isInit = false.obs, isPostInit = false.obs;
  final RxString postInitMessage = ''.obs;
  String cachePath = '';
  String path = '';
  String boorusPath = '';

  final Rx<UpdateInfo?> updateInfo = Rxn(null);

  ////////////////////////////////////////////////////

  // runtime settings vars
  bool hasHydrus = false;
  final RxString discordURL = RxString(Constants.discordURL);

  // debug toggles
  bool blurImages = kDebugMode ? Constants.blurImagesDefaultDev : false;

  ////////////////////////////////////////////////////

  final RxList<Booru> booruList = RxList<Booru>([]);

  int tagsFiltersMetadataVersion = 0;
  int booruListVersion = 0;
  final Map<String, ({Timer timer, Future<void> Function() save})> _settingsSaveDebounceTimers = {};
  final Map<String, Future<void> Function()> _pendingSettingsSaves = {};
  final Map<String, Future<void>> _fileWriteQueues = {};
  Future<void> _settingsSaveQueue = Future<void>.value();
  bool _settingsSaveBatchScheduled = false;
  bool scheduledSettingsSavesPaused = false;
  final backupRecoveryRetry = ValueNotifier<Future<void> Function()?>(null);

  static const Duration updateCheckInterval = Duration(hours: 12);
  Timer? _updateCheckTimer;
  Future<void>? _activeUpdateCheck;
  bool _updateFeedbackRequested = false;

  void dispose() {
    _updateCheckTimer?.cancel();
    unawaited(flushPendingSettingsSaves());
  }

  void _startPeriodicUpdateChecks() {
    _updateCheckTimer?.cancel();
    _updateCheckTimer = Timer.periodic(updateCheckInterval, (_) {
      unawaited(checkUpdate());
    });
  }

  int currentColumnCount(BuildContext context) {
    return context.isPortrait ? SX.portraitColumns.value : SX.landscapeColumns.value;
  }

  Future<bool> loadFromJSON(String jsonString, bool setMissingKeys) async {
    Map<String, dynamic> json = {};
    try {
      json = jsonDecode(jsonString);
    } catch (e, s) {
      Logger.Inst().log(
        'Failed to parse settings config $e',
        'SettingsHandler',
        'loadFromJSON',
        LogTypes.exception,
        s: s,
      );
    }

    SettingsRegistry.instance.loadFromJson(json, resetMissing: setMissingKeys);

    // Force mobile app mode until desktop UI is redone
    SX.appMode.state.value = AppMode.Mobile;

    return true;
  }

  Future<bool> loadSettings() async {
    if (path == '') {
      await setConfigDir();
    }
    if (cachePath == '') {
      cachePath = await ServiceHandler.getCacheDir();
    }

    // Register all setting definitions in the new registry (idempotent if already registered)
    if (SettingsRegistry.instance.isEmpty) {
      registerAllSettings();
    }

    if (await checkForSettings()) {
      await loadSettingsJson();
    } else {
      await saveSettings(restate: true);
    }

    final pickerValidation = await SettingsRegistry.instance.clearInaccessiblePickerValues();
    if (pickerValidation.clearedGlobal.isNotEmpty) {
      Logger.Inst().log(
        'Cleared inaccessible picker settings: ${pickerValidation.clearedGlobal.map((key) => key.jsonKey).join(', ')}',
        'SettingsHandler',
        'loadSettings',
        LogTypes.settingsError,
      );
      await saveSettings(restate: false);
    }
    return true;
  }

  Future<bool> loadDatabase(ValueChanged<String> onStatusUpdate) async {
    try {
      if (!Tools.isTestMode) {
        if (SX.dbEnabled.value) {
          await dbHandler.dbConnect(
            path,
            onStatusUpdate: onStatusUpdate,
          );
        } else {
          dbHandler = DBHandler();
        }
      }
      return true;
    } catch (e, s) {
      Logger.Inst().log(
        'loadDatabase error: $e',
        'SettingsHandler',
        'loadDatabase',
        LogTypes.exception,
        s: s,
      );
      return false;
    }
  }

  Future<bool> indexDatabase() async {
    try {
      if (!Tools.isTestMode) {
        if (SX.dbEnabled.value) {
          if (SX.indexesEnabled.value) {
            postInitMessage.value = '${loc.settings.database.indexingDatabase}...';
            await dbHandler.createIndexes(
              onCreate: () {
                postInitMessage.value = '${loc.settings.database.indexingDatabase}...\n${loc.thisMayTakeSomeTime}';
              },
            );
          } else {
            postInitMessage.value = '${loc.settings.database.droppingIndexes}...\n${loc.thisMayTakeSomeTime}';
            await dbHandler.dropIndexes();
          }
        }
      }
      return true;
    } catch (e, s) {
      Logger.Inst().log(
        'indexDatabase error: $e',
        'SettingsHandler',
        'indexDatabase',
        LogTypes.exception,
        s: s,
      );
      return false;
    }
  }

  Future<bool> checkForSettings() {
    final File settingsFile = File('${path}settings.json');
    return settingsFile.exists();
  }

  Future<void> loadSettingsJson() async {
    final File settingsFile = File('${path}settings.json');
    final String settings = await settingsFile.readAsString();
    await loadFromJSON(settings, true);
  }

  Future<bool> saveSettings({required bool restate}) async {
    await getStoragePermission();
    if (path == '') {
      await setConfigDir();
    }
    await Directory(path).create(recursive: true);

    final json = SettingsRegistry.instance.toJson();
    json['version'] = Constants.updateInfo.versionName;
    json['build'] = Constants.updateInfo.buildNumber;

    final File settingsFile = File('${path}settings.json');
    await _writeJsonAtomically(settingsFile, json);
    onDownloadConfigurationChanged?.call();

    if (restate) {
      final searchHandler = SearchHandler.instance;
      searchHandler.filterCurrentFetched();
      unawaited(
        Future.delayed(const Duration(seconds: 1)).then((_) {
          searchHandler.rootRestate?.call();
        }),
      );
    }
    return true;
  }

  void scheduleSettingsSave({
    bool debounce = false,
    bool restate = false,
    String? booruName,
  }) {
    // Restore explicitly checkpoints state. Do not retain callbacks that could
    // persist partially imported values after a rollback.
    if (scheduledSettingsSavesPaused) return;
    Future<void> save() async {
      if (booruName != null) {
        Booru? booru;
        for (final item in booruList) {
          if (item.name == booruName) {
            booru = item;
            break;
          }
        }
        if (booru != null) {
          await saveBooru(booru, onlySave: true);
        }
        return;
      }
      await saveSettings(restate: restate);
    }

    final key = booruName ?? '__global__';
    if (debounce) {
      _settingsSaveDebounceTimers[key]?.timer.cancel();
      final timer = Timer(
        const Duration(milliseconds: 600),
        () {
          _settingsSaveDebounceTimers.remove(key);
          _enqueueSettingsSave(key, save);
        },
      );
      _settingsSaveDebounceTimers[key] = (timer: timer, save: save);
      return;
    }

    _settingsSaveDebounceTimers.remove(key)?.timer.cancel();
    _enqueueSettingsSave(key, save);
  }

  void _enqueueSettingsSave(String key, Future<void> Function() save) {
    _pendingSettingsSaves[key] = save;
    if (_settingsSaveBatchScheduled) return;
    _settingsSaveBatchScheduled = true;
    scheduleMicrotask(_submitPendingSettingsSaves);
  }

  void _submitPendingSettingsSaves() {
    if (!_settingsSaveBatchScheduled) return;
    _settingsSaveBatchScheduled = false;
    if (_pendingSettingsSaves.isEmpty) return;

    final saves = _pendingSettingsSaves.values.toList(growable: false);
    _pendingSettingsSaves.clear();
    _settingsSaveQueue = _settingsSaveQueue.then((_) async {
      for (final save in saves) {
        try {
          await save();
        } catch (e, s) {
          Logger.Inst().log(
            'Failed to persist settings: $e',
            'SettingsHandler',
            '_submitPendingSettingsSaves',
            LogTypes.settingsError,
            s: s,
          );
        }
      }
    });
  }

  /// Flushes debounced and queued writes in call order.
  Future<void> flushPendingSettingsSaves() async {
    final debounced = _settingsSaveDebounceTimers.entries.toList(growable: false);
    _settingsSaveDebounceTimers.clear();
    for (final entry in debounced) {
      entry.value.timer.cancel();
      _pendingSettingsSaves[entry.key] = entry.value.save;
    }
    if (_pendingSettingsSaves.isNotEmpty) {
      _settingsSaveBatchScheduled = true;
    }

    while (true) {
      _submitPendingSettingsSaves();
      final queue = _settingsSaveQueue;
      await queue;
      if (identical(queue, _settingsSaveQueue) && !_settingsSaveBatchScheduled && _pendingSettingsSaves.isEmpty) {
        // Direct saveSettings/saveBooru calls also use these per-file queues.
        if (_fileWriteQueues.isNotEmpty) {
          await Future.wait(_fileWriteQueues.values.toList());
          continue;
        }
        return;
      }
    }
  }

  Future<void> _writeJsonAtomically(File file, Object? value) =>
      _queueFileOperation(file, () => _writeJsonFile(file, value));

  Future<void> _writeJsonFile(File file, Object? value) async {
    await file.parent.create(recursive: true);
    final tempFile = File('${file.path}.tmp');
    try {
      await tempFile.writeAsString(jsonEncode(value), flush: true);
      await tempFile.rename(file.path);
    } finally {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (e, s) {
        Logger.Inst().log(
          'Failed to clean temporary config: $e',
          'SettingsHandler',
          '_writeJsonAtomically',
          LogTypes.settingsError,
          s: s,
        );
      }
    }
  }

  Future<void> _queueFileOperation(File file, Future<void> Function() operation) {
    // Serialize case aliases too, even when importing on a case-sensitive OS.
    final queueKey = p.normalize(p.absolute(file.path)).toLowerCase();
    final previousWrite = _fileWriteQueues[queueKey] ?? Future<void>.value();
    final write = previousWrite.catchError((Object _) {}).then((_) => operation());
    _fileWriteQueues[queueKey] = write;
    return write.whenComplete(() {
      if (identical(_fileWriteQueues[queueKey], write)) {
        _fileWriteQueues.remove(queueKey);
      }
    });
  }

  Future<bool> loadBoorus() async {
    final List<Booru> tempList = [];
    hasHydrus = false;
    try {
      if (path == '') {
        await setConfigDir();
      }

      final Directory directory = Directory(boorusPath);
      List<FileSystemEntity> files = [];
      if (await directory.exists()) {
        await _recoverBooruTempFiles(directory);
        files = await directory.list(followLinks: false).toList();
      }

      if (files.isNotEmpty) {
        for (int i = 0; i < files.length; i++) {
          if (files[i] is File && p.extension(files[i].path) == '.json') {
            final booruFile = files[i] as File;
            try {
              final Booru booruFromFile = Booru.fromJSON(await booruFile.readAsString());
              final bool isSaveable = BooruType.saveable.contains(booruFromFile.type);
              if (isSaveable &&
                  _isSafeBooruName(booruFromFile.name) &&
                  !tempList.any((booru) => booru.name == booruFromFile.name)) {
                tempList.add(booruFromFile);
              }

              if (booruFromFile.type?.isHydrus == true) {
                hasHydrus = true;
              }
            } catch (e, s) {
              Logger.Inst().log(
                'Failed to load config ${p.basename(booruFile.path)}: $e',
                'SettingsHandler',
                'loadBoorus',
                LogTypes.settingsError,
                s: s,
              );
            }
          }
        }
      }

      // Load per-booru setting overrides into the registry
      final registry = SettingsRegistry.instance;
      for (final oldBooru in booruList) {
        if (oldBooru.name != null && !tempList.any((booru) => booru.name == oldBooru.name)) {
          registry.removeAllOverridesForBooru(oldBooru.name!, save: false);
        }
      }
      for (final booru in tempList) {
        if (booru.name != null) {
          registry.loadOverridesFromMap(booru.name!, booru.settingOverrides, replace: true);
        }
      }

      final pickerValidation = await registry.clearInaccessiblePickerValues(
        includeGlobal: false,
        booruNames: tempList.map((booru) => booru.name).whereType<String>(),
      );
      for (final entry in pickerValidation.clearedOverrides.entries) {
        final booru = tempList.where((candidate) => candidate.name == entry.key).firstOrNull;
        if (booru == null) continue;
        Logger.Inst().log(
          'Cleared inaccessible picker overrides for ${entry.key}: '
              '${entry.value.map((key) => key.jsonKey).join(', ')}',
          'SettingsHandler',
          'loadBoorus',
          LogTypes.settingsError,
        );
        await saveBooru(booru, onlySave: true);
      }

      if (SX.dbEnabled.value && tempList.isNotEmpty) {
        tempList.add(Booru(loc.favourites, BooruType.Favourites, '', '', ''));
        tempList.add(Booru(loc.downloads, BooruType.Downloads, '', '', ''));
      }
    } catch (e, s) {
      Logger.Inst().log(
        'Failed to load boorus $e',
        'SettingsHandler',
        'loadBoorus',
        LogTypes.exception,
        s: s,
      );
    }

    booruList.value = tempList;
    booruListVersion++;
    onDownloadConfigurationChanged?.call();

    if (tempList.isNotEmpty) {
      unawaited(sortBooruList());
    }
    return true;
  }

  Future<void> _recoverBooruTempFiles(Directory directory) async {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || p.extension(entity.path, 2) != '.json.tmp') continue;
      final primary = File(p.withoutExtension(entity.path));
      await _queueFileOperation(primary, () async {
        if (await primary.exists()) return;
        try {
          final booru = Booru.fromJSON(await entity.readAsString());
          if (booru.type?.isSaveable != true ||
              !_isSafeBooruName(booru.name) ||
              p.basenameWithoutExtension(primary.path) != booru.name) {
            return;
          }
          await entity.rename(primary.path);
        } catch (e, s) {
          Logger.Inst().log(
            'Cannot recover config ${p.basename(entity.path)}: $e',
            'SettingsHandler',
            '_recoverBooruTempFiles',
            LogTypes.settingsError,
            s: s,
          );
        }
      });
    }
  }

  bool _isSafeBooruName(String? name) {
    if (name == null ||
        name.trim().isEmpty ||
        name == '.' ||
        name == '..' ||
        RegExp(r'[\\/\x00-\x1F]').hasMatch(name)) {
      return false;
    }
    if (!Platform.isWindows) return true;
    return !RegExp('[:*?"<>|]').hasMatch(name) &&
        !RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)', caseSensitive: false).hasMatch(name);
  }

  /// Imports a new configuration without replacing its overrides with local state.
  /// Sync imports exclude device-specific overrides; local imports retain them.
  Future<bool> importBooru(Booru incoming, {bool syncableOnly = false}) async {
    if (incoming.type?.isSaveable != true ||
        !_isSafeBooruName(incoming.name) ||
        !ContentPolicy.isBooruAllowed(incoming)) {
      return false;
    }
    if (path.isEmpty) await setConfigDir();
    final name = incoming.name!;
    final file = File(p.join(boorusPath, '$name.json'));
    return _queueBooruImport(file, name, incoming, syncableOnly: syncableOnly);
  }

  Future<bool> _queueBooruImport(File file, String name, Booru incoming, {required bool syncableOnly}) async {
    var importedSuccessfully = false;
    await _queueFileOperation(file, () async {
      if (booruList.any((booru) => booru.name?.toLowerCase() == name.toLowerCase()) || await file.exists()) {
        return;
      }
      final registry = SettingsRegistry.instance;
      final imported = Booru.fromMap(incoming.toJson())
        ..settingOverrides = registry.normalizeOverrides(incoming.settingOverrides, syncableOnly: syncableOnly);
      await _writeJsonFile(file, imported.toJson());
      registry.loadOverridesFromMap(name, imported.settingOverrides, replace: true);
      booruList.add(imported);
      booruListVersion++;
      await sortBooruList();
      importedSuccessfully = true;
    });
    return importedSuccessfully;
  }

  /// Publishes source settings to loaded tabs after an override editor closes.
  Future<void> applyBooruSettings(String booruName) async {
    await flushPendingSettingsSaves();
    if (!GetIt.instance.isRegistered<SearchHandler>()) return;
    final search = SearchHandler.instance;
    for (final tab in search.tabs.toList(growable: false)) {
      if (tab.selectedBooru.value.name == booruName ||
          (tab.secondaryBoorus.value ?? <Booru>[]).any((booru) => booru.name == booruName)) {
        tab.booruHandler.refilterAll();
      }
    }
    search.rootRestate?.call();
  }

  Future<void> sortBooruList() async {
    final List<Booru> sorted = [
      ...booruList,
    ]; // spread the array just in case, to guarantee that we don't affect the original value
    sorted.sort((a, b) {
      // sort alphabetically
      return a.name!.toLowerCase().compareTo(b.name!.toLowerCase());
    });

    int prefIndex = 0;
    final pref = SX.prefBooru.value;
    for (int i = 0; i < sorted.length; i++) {
      if (sorted[i].name == pref && pref.isNotEmpty) {
        prefIndex = i;
        // print("prefIndex is" + prefIndex.toString());
      }
    }
    if (prefIndex != 0) {
      // move default booru to top
      // print("Booru pref found in booruList");
      final Booru tmp = sorted.elementAt(prefIndex);
      sorted.remove(tmp);
      sorted.insert(0, tmp);
      // print("booruList is");
      // print(sorted);
    }

    final int favsIndex = sorted.indexWhere((el) => el.type?.isFavourites == true);
    if (favsIndex != -1) {
      // move favourites to the end
      final Booru tmp = sorted.elementAt(favsIndex);
      sorted.remove(tmp);
      sorted.add(tmp);
    }

    final int dlsIndex = sorted.indexWhere((el) => el.type?.isDownloads == true);
    if (dlsIndex != -1) {
      // move downloads to the end
      final Booru tmp = sorted.elementAt(dlsIndex);
      sorted.remove(tmp);
      sorted.add(tmp);
    }

    booruList.value = sorted;
    booruListVersion++;
  }

  Future<bool> saveBooru(Booru booru, {bool onlySave = false}) async {
    if (!_isSafeBooruName(booru.name) || !ContentPolicy.isBooruAllowed(booru)) {
      return false;
    }

    if (path == '') {
      await setConfigDir();
    }

    // Sync per-booru setting overrides from registry back to the booru object
    if (booru.name != null) {
      booru.settingOverrides = SettingsRegistry.instance.saveOverridesToMap(booru.name!);
    }

    await Directory(boorusPath).create(recursive: true);
    final File booruFile = File('$boorusPath${booru.name}.json');
    await _writeJsonAtomically(booruFile, booru.toJson());
    onDownloadConfigurationChanged?.call();

    if (!onlySave) {
      // used only to avoid duplication after migration to json format
      // TODO remove condition when migration logic is removed
      booruList.add(booru);
      booruListVersion++;
      unawaited(sortBooruList());
    }
    return true;
  }

  /// Replaces an existing booru without deleting its working configuration
  /// before the replacement and related preference changes are durable.
  Future<bool> replaceBooru(Booru original, Booru replacement) async {
    if (!ContentPolicy.isBooruAllowed(replacement)) return false;
    await flushPendingSettingsSaves();

    final oldName = original.name;
    final newName = replacement.name;
    if (oldName == null || newName == null || !_isSafeBooruName(oldName) || !_isSafeBooruName(newName)) return false;

    final registry = SettingsRegistry.instance;
    final renamed = oldName != newName;
    final samePhysicalFile =
        oldName == newName ||
        ((Platform.isWindows || Platform.isMacOS || Platform.isIOS) && oldName.toLowerCase() == newName.toLowerCase());
    final wasPreferred = SX.prefBooru.value == oldName;
    var replacementWritten = false;
    var preferenceUpdated = false;

    if (renamed) {
      registry.removeAllOverridesForBooru(newName, save: false);
      registry.copyOverrides(oldName, newName, save: false);
    }

    try {
      if (!await saveBooru(replacement, onlySave: true)) {
        if (renamed) registry.removeAllOverridesForBooru(newName, save: false);
        return false;
      }
      replacementWritten = true;

      if (renamed && wasPreferred) {
        SX.prefBooru.state.setValue(newName, save: false);
        preferenceUpdated = true;
        await saveSettings(restate: false);
      }

      if (renamed && !samePhysicalFile) {
        await _deleteBooruFile(original);
      }
      if (renamed) {
        registry.removeAllOverridesForBooru(oldName, save: false);
      }

      await loadBoorus();
      return true;
    } catch (e, s) {
      if (preferenceUpdated) {
        SX.prefBooru.state.setValue(oldName, save: false);
        try {
          await saveSettings(restate: false);
        } catch (rollbackError, rollbackStack) {
          Logger.Inst().log(
            'Failed to restore preferred booru after edit failure: $rollbackError',
            'SettingsHandler',
            'replaceBooru',
            LogTypes.settingsError,
            s: rollbackStack,
          );
        }
      }

      if (replacementWritten) {
        try {
          if (samePhysicalFile) {
            await saveBooru(original, onlySave: true);
          } else {
            await saveBooru(original, onlySave: true);
            await _deleteBooruFile(replacement);
          }
        } catch (rollbackError, rollbackStack) {
          Logger.Inst().log(
            'Failed to restore booru config after edit failure: $rollbackError',
            'SettingsHandler',
            'replaceBooru',
            LogTypes.settingsError,
            s: rollbackStack,
          );
        }
      }

      if (renamed) {
        registry.removeAllOverridesForBooru(newName, save: false);
      }
      await loadBoorus();
      Logger.Inst().log(
        'Failed to replace booru $oldName with $newName: $e',
        'SettingsHandler',
        'replaceBooru',
        LogTypes.settingsError,
        s: s,
      );
      rethrow;
    }
  }

  Future<void> _deleteBooruFile(Booru booru) async {
    final booruFile = File('$boorusPath${booru.name}.json');
    await _queueFileOperation(booruFile, () async {
      if (await booruFile.exists()) {
        await booruFile.delete();
      }
    });
  }

  Future<bool> deleteBooru(Booru booru, {bool removeOverrides = true}) async {
    await _deleteBooruFile(booru);

    // Clean up in-memory per-booru setting overrides
    if (removeOverrides && booru.name != null) {
      SettingsRegistry.instance.removeAllOverridesForBooru(booru.name!, save: false);
    }

    if (SX.prefBooru.value == booru.name) {
      SX.prefBooru.state.value = '';
      await saveSettings(restate: true);
    }
    booruList.remove(booru);
    booruListVersion++;
    onDownloadConfigurationChanged?.call();
    unawaited(sortBooruList());
    return true;
  }

  // TODO add more tags?
  static const List<String> soundTags = [
    'sound',
    'sound_edit',
    'has_audio',
    'voice_acted',
  ];

  static const List<String> aiTags = [
    'ai_art',
    'ai-art',
    'ai_assisted',
    'ai-assisted',
    'ai_created',
    'ai-created',
    'ai_generated',
    'ai-generated',
    'generated_by_ai',
    'novelai',
    'stable_diffusion',
    'stable-diffusion',
  ];

  TagsListData parseTagsList(List<Tag> itemTags, {bool isCapped = true}) {
    final List<String> cleanItemTags = cleanTagsList(itemTags);
    final hidden = SX.hiddenTags.value;
    final marked = SX.markedTags.value;
    List<String> hiddenInItem = cleanItemTags.where(hidden.contains).toList();
    List<String> markedInItem = cleanItemTags.where(marked.contains).toList();
    final List<String> soundInItem = soundTags.where(cleanItemTags.contains).toList();
    final List<String> aiInItem = aiTags.where(cleanItemTags.contains).toList();

    if (isCapped) {
      if (hiddenInItem.length > 5) {
        hiddenInItem = [...hiddenInItem.take(5), '...'];
      }
      if (markedInItem.length > 5) {
        markedInItem = [...markedInItem.take(5), '...'];
      }
    }

    return TagsListData(hiddenInItem, markedInItem, soundInItem, aiInItem);
  }

  bool containsHidden(List<String> itemTags) {
    return itemTags.any(SX.hiddenTags.value.contains);
  }

  bool containsMarked(List<String> itemTags) {
    return itemTags.any(SX.markedTags.value.contains);
  }

  bool containsSound(List<String> itemTags) {
    return itemTags.any(soundTags.contains);
  }

  bool containsAI(List<String> itemTags) {
    return itemTags.any(aiTags.contains);
  }

  void addTagToList(String type, String tag) {
    bool changed = false;
    switch (type) {
      case 'hated':
      case 'hidden':
        changed = true;
        SX.hiddenTags.state.value = [...SX.hiddenTags.value, tag];
        break;
      case 'loved':
      case 'marked':
        changed = true;
        SX.markedTags.state.value = [...SX.markedTags.value, tag];
        break;
      default:
        break;
    }
    if (changed) {
      tagsFiltersMetadataVersion++;
    }
    saveSettings(restate: false);
  }

  void removeTagFromList(String type, String tag) {
    bool changed = false;
    switch (type) {
      case 'hated':
      case 'hidden':
        changed = true;
        SX.hiddenTags.state.value = SX.hiddenTags.value.where((t) => t != tag).toList();
        break;
      case 'loved':
      case 'marked':
        changed = true;
        SX.markedTags.state.value = SX.markedTags.value.where((t) => t != tag).toList();
        break;
      default:
        break;
    }
    if (changed) {
      tagsFiltersMetadataVersion++;
    }
    saveSettings(restate: false);
  }

  List<String> cleanTagsList(List<Tag> tags) {
    List<String> cleanTags = [];
    cleanTags = tags
        .where((tag) => tag.fullString.isNotEmpty)
        .map((tag) => tag.fullString.trim().toLowerCase())
        .toList();
    cleanTags.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return cleanTags;
  }

  Future<void> checkUpdate({bool withMessage = false}) {
    if (Tools.isTestMode) {
      return Future.value();
    }

    final activeCheck = _activeUpdateCheck;
    if (withMessage) _updateFeedbackRequested = true;
    if (activeCheck != null) {
      return activeCheck;
    }

    _updateFeedbackRequested = withMessage;
    final check = _checkUpdate();
    _activeUpdateCheck = check;
    return check.whenComplete(() {
      if (identical(_activeUpdateCheck, check)) {
        _activeUpdateCheck = null;
        _updateFeedbackRequested = false;
      }
    });
  }

  Future<void> _checkUpdate() async {
    // const String fakeUpdate = '123'; // for tests // broken string
    // const Map<String, dynamic> = {}; // for tests // full json here

    try {
      const String updateFileName = EnvironmentConfig.isFromStore ? 'update_store_losn.json' : 'update.json';
      final response = await DioNetwork.get(
        'https://raw.githubusercontent.com/NO-ob/LoliSnatcher_Droid/master/$updateFileName',
      );
      final decodedJson = response.data is String
          ? jsonDecode(response.data)
          : (response.data is Map ? response.data : <String, dynamic>{});
      final Map<String, dynamic> json = decodedJson is Map
          ? decodedJson.map((key, value) => MapEntry(key.toString(), value))
          : <String, dynamic>{};
      if (json.isEmpty) {
        throw Exception('Update file is empty');
      }

      try {
        Logger.Inst().log(
          jsonEncode(json),
          'SettingsHandler',
          'checkUpdate',
          LogTypes.settingsError,
        );
      } catch (_) {}

      String updateString(String key, String fallback) {
        final value = json[key];
        if (value == null) {
          return fallback;
        }

        final text = value.toString();
        return text.isEmpty ? fallback : text;
      }

      int updateInt(String key, int fallback) {
        final value = json[key];
        if (value is int) {
          return value;
        }
        if (value is num) {
          return value.toInt();
        }

        return int.tryParse(value?.toString() ?? '') ?? fallback;
      }

      bool updateBool(String key, bool fallback) {
        final value = json[key];
        if (value is bool) {
          return value;
        }
        if (value is num) {
          return value != 0;
        }

        return switch (value?.toString().trim().toLowerCase()) {
          'true' || '1' || 'yes' => true,
          'false' || '0' || 'no' => false,
          _ => fallback,
        };
      }

      updateInfo.value = UpdateInfo(
        versionName: updateString('version_name', '0.0.0'),
        buildNumber: updateInt('build_number', 0),
        title: updateString('title', '...'),
        changelog: updateString('changelog', '...'),
        isInStore: updateBool('is_in_store', false),
        isImportant: updateBool('is_important', false),
        storePackage: updateString('store_package', ''),
        githubURL: updateString('github_url', 'https://github.com/NO-ob/LoliSnatcher_Droid/releases/latest'),
      );

      final String discordFromGithub = updateString('discord_url', '');
      if (discordFromGithub.isNotEmpty) {
        // overwrite included discord url if it's not the same as the one in update info
        if (discordFromGithub != discordURL.value) {
          discordURL.value = discordFromGithub;
        }
      }

      if (Constants.updateInfo.buildNumber < (updateInfo.value!.buildNumber)) {
        // if current build number is less than update build number in json
        if (EnvironmentConfig.isFromStore) {
          // installed from store
          if (updateInfo.value!.isInStore) {
            // app is still in store
            showUpdate(_updateFeedbackRequested || updateInfo.value!.isImportant);
          } else {
            // app was removed from store
            // then always notify user so they can move to github version and get news about removal
            showUpdate(true);
          }
        } else {
          // installed from github
          showUpdate(_updateFeedbackRequested || updateInfo.value!.isImportant);
        }
      } else {
        final secureStorageHandler = SecureStorageHandler.instance;
        final viewedAtBuild = int.tryParse(
          await secureStorageHandler.read(SecureStorageKey.viewedUpdateChangelogForBuild) ?? '',
        );
        if (booruList.isEmpty) {
          // don't bother new (no boorus) users until next update
          await secureStorageHandler.write(
            SecureStorageKey.viewedUpdateChangelogForBuild,
            Constants.updateInfo.buildNumber.toString(),
          );
        } else if (viewedAtBuild == null || viewedAtBuild < Constants.updateInfo.buildNumber) {
          await secureStorageHandler.write(
            SecureStorageKey.viewedUpdateChangelogForBuild,
            Constants.updateInfo.buildNumber.toString(),
          );
          showUpdate(true, isAfterUpdate: true);
        } else {
          if (_updateFeedbackRequested) {
            // otherwise show latest version message
            showLastVersionMessage();
          }
        }
      }
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        'SettingsHandler',
        'checkUpdate',
        LogTypes.settingsError,
        s: s,
      );
      if (_updateFeedbackRequested) {
        FlashElements.showSnackbar(
          title: Text(
            loc.settings.checkForUpdates.updateCheckError,
            style: const TextStyle(fontSize: 20),
          ),
          content: Text(
            e.toString(),
          ),
          sideColor: Colors.red,
          leadingIcon: Icons.update,
          leadingIconColor: Colors.red,
        );
      }
    }
  }

  void showLastVersionMessage() {
    FlashElements.showSnackbar(
      title: Text(
        loc.settings.checkForUpdates.youHaveLatestVersion,
        style: const TextStyle(fontSize: 20),
      ),
      sideColor: Colors.green,
      leadingIcon: Icons.update,
      leadingIconColor: Colors.green,
      actionsBuilder: (context, controller) {
        return [
          ElevatedButton.icon(
            onPressed: () {
              controller.dismiss();
              showUpdate(
                true,
                isAfterUpdate: true,
              );
            },
            icon: const Icon(Icons.list_alt_rounded),
            label: Text(
              loc.settings.checkForUpdates.viewLatestChangelog,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ];
      },
    );
  }

  void showUpdate(
    bool showMessage, {
    bool isAfterUpdate = false,
  }) {
    // ignore: no_leading_underscores_for_local_identifiers
    final _updateInfo = isAfterUpdate ? Constants.updateInfo : updateInfo.value;
    if (showMessage && _updateInfo != null) {
      const bool isFromStore = EnvironmentConfig.isFromStore;

      final bool isDiffVersion = Constants.updateInfo.buildNumber < _updateInfo.buildNumber;

      final ctx = NavigationHandler.instance.navContext;

      SettingsPageOpen(
        context: ctx,
        page: (_) => Scaffold(
          appBar: SettingsAppBar(
            title:
                '${isDiffVersion ? loc.settings.checkForUpdates.updateAvailable : '${isAfterUpdate ? loc.settings.checkForUpdates.whatsNew : loc.settings.checkForUpdates.updateChangelog}:'} ${_updateInfo.versionName}+${_updateInfo.buildNumber}',
          ),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (isDiffVersion) ...[
                          Text(
                            '${loc.settings.checkForUpdates.currentVersion}: ${Constants.updateInfo.versionName}+${Constants.updateInfo.buildNumber}',
                          ),
                          const Text(''),
                        ],
                        Text(
                          _updateInfo.title,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Text(''),
                        Text(
                          loc.settings.checkForUpdates.changelog,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const Text(''),
                        Text(_updateInfo.changelog),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      ElevatedButton.icon(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                        },
                        icon: const Icon(Icons.close),
                        label: Text(isDiffVersion ? loc.later : loc.close),
                      ),
                      const SizedBox(width: 16),
                      if (isFromStore && _updateInfo.isInStore)
                        ElevatedButton.icon(
                          onPressed: () {
                            // try {
                            //   launchUrlString("market://details?id=" + _updateInfo.storePackage);
                            // } on PlatformException catch(e) {
                            //   launchUrlString("https://play.google.com/store/apps/details?id=" + _updateInfo.storePackage);
                            // }
                            launchUrlString(
                              'https://play.google.com/store/apps/details?id=${_updateInfo.storePackage}',
                              mode: LaunchMode.externalApplication,
                            );
                            Navigator.of(ctx).pop();
                          },
                          icon: const Icon(Icons.play_arrow),
                          label: Text(loc.settings.checkForUpdates.visitPlayStore),
                        )
                      else
                        ElevatedButton.icon(
                          onPressed: () {
                            launchUrlString(
                              _updateInfo.githubURL,
                              mode: LaunchMode.externalApplication,
                            );
                            Navigator.of(ctx).pop();
                          },
                          icon: const Icon(Icons.exit_to_app),
                          label: Text(loc.settings.checkForUpdates.visitReleases),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ).open();
    }
  }

  Future<void> setConfigDir() async {
    // print('-=-=-=-=-=-=-=-');
    // print(Platform.environment);
    path = await ServiceHandler.getConfigDir();
    boorusPath = '${path}boorus/';
    return;
  }

  Future<void> setLocale(AppLocale? locale) async {
    final enabledLocale = AppLocaleExt.allowedValues.contains(locale) ? locale : null;
    SX.locale.state.value = enabledLocale;
    // Device changes are handled by MainApp so they also respect the allowlist.
    await LocaleSettings.setLocale(enabledLocale ?? AppLocaleExt.findDeviceLocale());
    if (Platform.isAndroid || Platform.isIOS) {
      await downloadPlatform.invokeMethod<void>('notificationLocale', enabledLocale?.languageTag);
    }
  }

  Future<void> initialize() async {
    if (isInit.value == true) {
      return;
    }

    try {
      await getStoragePermission();
      await loadSettings();
      await Logger.setLogcatCaptureEnabled(SX.captureLogcat.value);
      await setLocale(SX.locale.value);
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        'SettingsHandler',
        'initialize',
        LogTypes.settingsError,
        s: s,
      );
      FlashElements.showSnackbar(
        title: Text(
          loc.init.initError,
          style: const TextStyle(fontSize: 20),
        ),
        content: Text(
          e.toString(),
        ),
        sideColor: Colors.red,
        leadingIcon: Icons.error,
        leadingIconColor: Colors.red,
      );
    }

    Logger.Inst().log(
      'isFromStore(losn): ${EnvironmentConfig.isFromStore}',
      'SettingsHandler',
      'initialize',
      null,
    );

    // print('=-=-=-=-=-=-=-=-=-=-=-=-=');
    // print(toJSON());
    // print(jsonEncode(toJSON()));

    alice = Alice(
      quickShareAction: Platform.isWindows
          ? (call) async {
              await ClipboardUtils.copyTextToClipboard(
                await AliceSaveHelper.buildCallLog(call),
              );
            }
          : null,
    );

    if (Platform.isAndroid && SX.extPathOverride.value.isNotEmpty) {
      unawaited(SAFFileCache.instance.populate(SX.extPathOverride.value));
    }

    isInit.value = true;
    return;
  }

  Future<void> postInit(AsyncCallback externalAction) async {
    if (isPostInit.value == true) {
      return;
    }

    try {
      await _runAfterUpdateBackupIfDue();

      postInitMessage.value = loc.init.settingUpProxy;
      await initProxy();

      switch (SX.videoBackendMode.value) {
        case VideoBackendMode.normal:
          MediaKitVideoPlayer.registerNative();
          break;
        case VideoBackendMode.mpv:
          MediaKitVideoPlayer.registerWith();
          break;
        case VideoBackendMode.mdk:
          fvp.registerWith();
          break;
      }

      postInitMessage.value = loc.init.loadingDatabase;
      await loadDatabase((newStatus) {
        postInitMessage.value = 'Fixing data in the database...\nThis may take some time\n$newStatus';
      });
      await indexDatabase();
      if (booruList.isEmpty) {
        postInitMessage.value = loc.init.loadingBoorus;
        await loadBoorus();
      }
      await externalAction();
    } catch (e, s) {
      postInitMessage.value = loc.errorExclamation;
      Logger.Inst().log(
        e.toString(),
        'SettingsHandler',
        'postInit',
        LogTypes.settingsError,
        s: s,
      );
      FlashElements.showSnackbar(
        title: Text(
          loc.init.initError,
          style: const TextStyle(fontSize: 20),
        ),
        content: Text(
          e.toString(),
        ),
        sideColor: Colors.red,
        leadingIcon: Icons.error,
        leadingIconColor: Colors.red,
      );
    }

    unawaited(checkUpdate());
    _startPeriodicUpdateChecks();

    isPostInit.value = true;
    postInitMessage.value = '';
    return;
  }

  Future<void> _runAfterUpdateBackupIfDue() async {
    try {
      await AutoBackupService().runAfterUpdateIfDue(() async {
        postInitMessage.value = loc.init.backingUpDataAfterUpdate;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        'SettingsHandler',
        'runAfterUpdateBackup',
        LogTypes.settingsLoad,
        s: s,
      );
    }
  }
}

class EnvironmentConfig {
  static const bool isFromStore = bool.fromEnvironment(
    'LS_IS_STORE',
    defaultValue: false,
  );

  static const bool isTesting = bool.fromEnvironment(
    'LS_IS_TESTING',
    defaultValue: false,
  );
}

class TagsListData {
  const TagsListData([
    this.hiddenTags = const [],
    this.markedTags = const [],
    this.soundTags = const [],
    this.aiTags = const [],
  ]);

  final List<String> hiddenTags;
  final List<String> markedTags;
  final List<String> soundTags;
  final List<String> aiTags;
}
