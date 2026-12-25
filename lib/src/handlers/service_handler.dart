import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:path_provider/path_provider.dart';

import 'package:lolisnatcher/src/data/settings/setting_key.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/services/ios_storage.dart';
import 'package:lolisnatcher/src/services/saf_file_cache.dart';
import 'package:lolisnatcher/src/services/image_memory_manager.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';
import 'package:lolisnatcher/src/utils/logger.dart';

//The ServiceHandler class calls kotlin functions in MainActivity.kt
class ServiceHandler {
  static void log(
    Object? e, {
    StackTrace? s,
  }) {
    Logger.Inst().log(
      e.toString(),
      'ServiceHandler',
      'log',
      LogTypes.exception,
      s: s,
    );
  }

  static const platform = MethodChannel('com.noaisu.loliSnatcher/services');

  static Future<void> callMediaScanner(String path) async {
    try {
      await platform.invokeMethod('scanMedia', {'path': path});
    } catch (e) {
      log(e);
    }
  }

  static Future<bool> saveFileToGallery(String path, String mediaType) async {
    if (!Platform.isIOS) return false;

    try {
      return await publishFileToPhotos(path, mediaType) != null;
    } catch (e) {
      log(e);
      return false;
    }
  }

  static Future<String?> publishFileToPhotos(String path, String mediaType) async {
    if (!Platform.isIOS) return null;
    return platform.invokeMethod<String>('saveFileToGallery', {'path': path, 'mediaType': mediaType});
  }

  static Future<void> restartApp({String? alias}) async {
    if (Platform.isWindows || Platform.isLinux) {
      await _restartDesktopApp();
      return;
    }

    if (Platform.isIOS) {
      await _closeIosAppForManualRestart();
      return;
    }

    try {
      final result = await platform.invokeMethod('restartApp', {'alias': alias});
      log('restartApp diagnostics: ${_encodeLogPayload(result)}');
    } catch (e, s) {
      log('restartApp failed: $e', s: s);
    }
  }

  static Future<void> _restartDesktopApp() async {
    try {
      final executable = Platform.resolvedExecutable;
      final args = Platform.executableArguments;
      final workingDirectory = File(executable).parent.path;
      await Process.start(
        executable,
        args,
        workingDirectory: workingDirectory,
        mode: ProcessStartMode.detached,
      );
      exit(0);
    } catch (e, s) {
      log('desktop restartApp failed: $e', s: s);
    }
  }

  static Future<void> _closeIosAppForManualRestart() async {
    try {
      log('restartApp requested on iOS, but iOS does not allow apps to relaunch themselves.');
      await SystemNavigator.pop(animated: true);
      await Future.delayed(const Duration(milliseconds: 500));
      exit(0);
    } catch (e, s) {
      log('iOS restartApp fallback failed: $e', s: s);
    }
  }

  static Future<int> getAndroidSDKVersion() async {
    int result = 0;
    try {
      result = await platform.invokeMethod('getSdkVersion');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> requestLocalNetworkPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await platform.invokeMethod<bool>('requestLocalNetworkPermission') ?? false;
    } catch (e, s) {
      log(e, s: s);
      return false;
    }
  }

  static Future<bool> hasLocalNetworkPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await platform.invokeMethod<bool>('hasLocalNetworkPermission') ?? false;
    } catch (e, s) {
      log(e, s: s);
      return false;
    }
  }

  // Gets main storage dir
  static Future<String> getExtDir() async {
    String result = '';
    try {
      if (Platform.isAndroid) {
        result = await platform.invokeMethod('getExtPath');
      } else if (Platform.isLinux) {
        result = Platform.environment['HOME']!;
      } else if (Platform.isWindows) {
        result = Platform.environment['LOCALAPPDATA']!;
      } else if (Platform.isIOS) {
        result = (await getApplicationDocumentsDirectory()).path;
      }
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String> setExtDir() async {
    String result = '';
    try {
      result = await platform.invokeMethod('setExtPath');
      log('Service handler got uri back: $result');
    } catch (e) {
      log(e);
    }
    // File(result+"/test.txt").create(recursive: true);
    return result;
  }

  static Future<String> getImageSAFUri() async {
    String result = '';
    try {
      result = await platform.invokeMethod('selectImage');
      log('Service handler got uri back: $result');
    } catch (e) {
      log(e);
    }
    // File(result+"/test.txt").create(recursive: true);
    return result;
  }

  static Future<Uint8List?> getSAFFile(String contentUri) async {
    Uint8List? result;
    try {
      result = await platform.invokeMethod('getFileBytes', {'uri': contentUri});
      log('Got file back');
    } catch (e) {
      log(e);
    }
    // File(result+"/test.txt").create(recursive: true);
    return result;
  }

  static Future<String> getSAFFileExtension(String contentUri) async {
    String result = '';
    try {
      result = await platform.invokeMethod('getFileExtension', {'uri': contentUri});
      log('Got file ext back');
      log(result);
    } catch (e) {
      log(e);
    }
    // File(result+"/test.txt").create(recursive: true);
    return result;
  }

  // This function only grants access until device reboot
  static Future<String> getSAFDirectoryAccess() async {
    String result = '';
    try {
      result = await platform.invokeMethod('getTempDirAccess');
      log('Got saf path back');
      log(result);
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String?> safDisplayName(String uri, {required bool directory}) async {
    if (!Platform.isAndroid || !uri.startsWith('content://')) return null;
    try {
      return await platform.invokeMethod<String>('safDisplayName', {'uri': uri, 'directory': directory});
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> canAccessSAFDirectory(String safUri) async {
    if (safUri.isEmpty || !Platform.isAndroid) return false;
    try {
      return await platform.invokeMethod<bool>('canAccessSafDirectory', {'uri': safUri}) ?? false;
    } catch (e) {
      log(e);
      return false;
    }
  }

  static Future<Uint8List?> getFileFromSAFDirectory(String safUri, String fileName) async {
    Uint8List? result;
    try {
      result = await platform.invokeMethod('getFileByName', {'uri': safUri, 'fileName': fileName});
      log('found file $fileName');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> existsFileFromSAFDirectory(String safUri, String fileName) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('existsFileByName', {'uri': safUri, 'fileName': fileName});
      log('found file $fileName $result');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> existsFileFromSAFDirectoryFast(String safUri, String fileName) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('existsFileByNameFast', {'uri': safUri, 'fileName': fileName});
      log('found file (fast) $fileName $result');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<List<String>> listFileNamesFromSAFDirectory(String safUri) async {
    try {
      final List<dynamic>? names = await platform.invokeMethod('listFileNames', {'uri': safUri});
      return names?.cast<String>() ?? [];
    } catch (e) {
      log(e);
      return [];
    }
  }

  static Future<String?> createFileStreamFromSAFDirectory(
    String fileName,
    String mediaType,
    String fileExt,
    String savePath,
  ) async {
    String? result;
    try {
      result = await platform.invokeMethod('createFileStream', {
        'fileName': fileName,
        'mediaType': mediaType,
        'fileExt': fileExt,
        'savePath': savePath,
      });
      log('created file $fileName $result');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> writeStreamToFileFromSAFDirectory(String safUri, Uint8List data) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('writeFileStream', {'uri': safUri, 'data': data}) ?? false;
      // log("wrote file stream $SAFUri");
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> closeStreamToFileFromSAFDirectory(String safUri) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('closeStreamToFile', {'uri': safUri}) ?? false;
      log('closed file stream $safUri');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> deleteStreamToFileFromSAFDirectory(String safUri) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('deleteStreamToFile', {'uri': safUri}) ?? false;
      log('deleted file stream $safUri');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> existsFileStreamFromSAFDirectory(String safUri) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('existsStreamToFile', {'uri': safUri});
      log('found file stream $safUri');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> deleteFileFromSAFDirectory(String safUri, String fileName) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('deleteFileByName', {'uri': safUri, 'fileName': fileName});
      log('deleted file $fileName');
      if (result) {
        SAFFileCache.instance.onFileDeleted(fileName, safUri: safUri);
      }
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String> getFilesByExt(String safUri, String fileExt) async {
    String result = '';
    try {
      result = await platform.invokeMethod('getTempDirAccess');
      log('Got saf path back');
      log(result);
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<bool> copySafFileToDir(String safUri, String fileName, String targetPath) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('copySafFileToDir', {
        'uri': safUri,
        'fileName': fileName,
        'targetPath': targetPath,
      });
    } catch (e) {
      log(e);
      result = false;
    }
    return result;
  }

  static Future<bool> copyFileToSafDir(
    String sourcePath,
    String fileName,
    String safUri,
    String mime,
  ) async {
    bool result = false;
    try {
      result = await platform.invokeMethod('copyFileToSafDir', {
        'sourcePath': sourcePath,
        'fileName': fileName,
        'uri': safUri,
        'mime': mime,
      });
    } catch (e) {
      log(e);
      result = false;
    }
    return result;
  }

  static Future<String> getConfigDir() async {
    String result = '';
    if (Platform.isAndroid) {
      result = '${await getExtDir()}/LoliSnatcher/config/'; // await platform.invokeMethod("getDocumentsPath"); ?
    } else if (Platform.isLinux) {
      result = '${await getExtDir()}/.loliSnatcher/config/';
    } else if (Platform.isWindows) {
      result = '${await getExtDir()}/LoliSnatcher/config/';
    } else if (Platform.isIOS) {
      result = '${(await IOSStorage.initialize()).config.path}/';
    }
    return result;
  }

  static Future<bool> testSAFPersistence(String path) async {
    log('test saf persistence');
    String result = '';
    try {
      result = await platform.invokeMethod('testSAF', {'uri': path});
      log('got saf result $result');
    } catch (e) {
      log(e);
    }
    return result == 'ok';
  }

  static Future<String> getDocumentsDir() async {
    String result = '';
    try {
      result = await platform.invokeMethod('getDocumentsPath');
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String?> chooseIosBackupDirectory() async {
    return platform.invokeMethod<String>('chooseBackupDirectory');
  }

  static Future<void> copyIosBackupToDirectory(String directory, File source, String fileName) async {
    await platform.invokeMethod<void>('copyBackupToDirectory', {
      'directory': directory,
      'sourcePath': source.path,
      'fileName': fileName,
    });
  }

  static Future<List<String>> listIosBackupDirectory(String directory) async {
    final names = await platform.invokeListMethod<String>('listBackupDirectory', {'directory': directory});
    return names ?? [];
  }

  static Future<void> deleteIosBackupFromDirectory(String directory, String fileName) async {
    await platform.invokeMethod<void>('deleteBackupFromDirectory', {
      'directory': directory,
      'fileName': fileName,
    });
  }

  static Future<String> getPicturesDir() async {
    if (Platform.isIOS) {
      final directory = (await IOSStorage.initialize()).downloads;
      await directory.create(recursive: true);
      return '${directory.path}/';
    }
    String result = '';
    try {
      if (Platform.isAndroid) {
        result = "${await platform.invokeMethod("getPicturesPath")}/LoliSnatcher/"; // "${await getExtDir()}/Pictures/LoliSnatcher/";
      } else if (Platform.isLinux) {
        result = '${await getExtDir()}/Pictures/LoliSnatcher/';
      } else if (Platform.isWindows) {
        result = '${await getExtDir()}/LoliSnatcher/Pictures/';
      }
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String> getDownloadsDir() async {
    String result = '';
    try {
      final dir = await getDownloadsDirectory();
      result = dir?.path ?? '${await getExtDir()}${Platform.pathSeparator}Downloads';
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String> getCacheDir() async {
    if (Platform.isIOS) {
      final directory = (await IOSStorage.initialize()).cachedFiles;
      await directory.create(recursive: true);
      return '${directory.path}/';
    }
    String result = '';
    try {
      if (Platform.isAndroid) {
        result = await platform.invokeMethod('getCachePath') + '/';
      } else if (Platform.isLinux) {
        result = '${await getExtDir()}/.loliSnatcher/cache/';
      } else if (Platform.isWindows) {
        result = '${await getExtDir()}/LoliSnatcher/cache/';
      }
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<String> getBackupsDir() async {
    if (Platform.isIOS) {
      final directory = (await IOSStorage.initialize()).backups;
      await directory.create(recursive: true);
      return '${directory.path}/';
    }
    return '${await getConfigDir()}update_backups/';
  }

  static Future<bool> loadShareTextIntent(String text) async {
    try {
      final result = await platform.invokeMethod('shareText', {'text': text});
      return Platform.isIOS ? result == true : true;
    } catch (e) {
      log(e);
      return false;
    }
  }

  static Future<bool> loadShareFileIntent(
    String filePath,
    String mimeType, {
    String? text,
  }) async {
    try {
      final result = await platform.invokeMethod(
        'shareFile',
        {
          'path': filePath,
          'mimeType': mimeType,
          'text': ?text,
        },
      );
      return Platform.isIOS ? result == true : true;
      // log('share closed');
    } catch (e) {
      log(e);
      return false;
    }
  }

  static void disableSleep({bool force = false}) {
    if (Platform.isAndroid && (SX.wakeLockEnabled.value || force)) {
      platform.invokeMethod('disableSleep');
    }
  }

  static void enableSleep() {
    if (Platform.isAndroid) {
      platform.invokeMethod('enableSleep');
    }
  }

  static Future<void> emptyCache() async {
    try {
      if (Platform.isAndroid) {
        await platform.invokeMethod('emptyCache');
      } else if (Platform.isIOS) {
        // ???
      } else if (Platform.isLinux || Platform.isWindows) {
        final String cacheD = await getCacheDir();
        final File cacheDir = File(cacheD);
        // TODO parse through possible folder list and don't do recursive to exclude wrong path problems
        await cacheDir.delete(recursive: true);
      }
    } catch (e) {
      log(e);
    }
    return;
  }

  static Future<void> deleteDB(SettingsHandler settingsHandler) async {
    if (Platform.isAndroid) {
      final File dbFile = File('${settingsHandler.path}store.db');
      log(settingsHandler.path);
      await dbFile.delete();
    }
  }

  static Future<void> setSystemUiVisibility(bool visible) async {
    await SystemChrome.setEnabledSystemUIMode(
      visible ? SystemUiMode.edgeToEdge : SystemUiMode.immersiveSticky,
      overlays: visible ? SystemUiOverlay.values : [],
    );
  }

  static Future<String> getIP() async {
    if (Platform.isAndroid) return await platform.invokeMethod<String>('getIP') ?? '';

    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    InternetAddress? preferred;
    var preferredRank = 3;
    for (final network in interfaces) {
      final name = network.name.toLowerCase();
      // Interface names are a heuristic; never present a known tunnel as the LAN address.
      if ([
            'utun',
            'tun',
            'tap',
            'wg',
            'veth',
            'vmnet',
            'vbox',
            'docker',
            'tailscale',
            'zerotier',
          ].any(name.startsWith) ||
          ['vpn', 'virtual', 'wireguard', 'wintun', 'hyper-v', 'loopback'].any(name.contains)) {
        continue;
      }
      final physical = [
        'en',
        'eth',
        'wl',
        'wi-fi',
        'wi fi',
        'wifi',
        'bridge',
        'ap',
        'usb',
        'rndis',
      ].any(name.startsWith);
      for (final address in network.addresses) {
        if (address.isLoopback || address.isLinkLocal) continue;
        final bytes = address.rawAddress;
        final private =
            bytes[0] == 10 ||
            (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
            (bytes[0] == 192 && bytes[1] == 168);
        final rank = physical
            ? 0
            : private
            ? 1
            : 2;
        if (rank < preferredRank) {
          preferred = address;
          preferredRank = rank;
        }
      }
    }
    return preferred?.address ?? '';
  }

  static Future<List<NetworkInterface>> getIPList() async {
    return NetworkInterface.list(type: InternetAddressType.IPv4);
  }

  static void setVolumeButtons(bool setActive) {
    if (Platform.isAndroid) {
      platform.invokeMethod('setVolumeButtons', {'setActive': setActive});
    }
  }

  static Future<Uint8List?> makeVidThumb(String videoURL) async {
    Uint8List? thumbnail;
    if (Platform.isAndroid) {
      thumbnail = await platform.invokeMethod('makeVidThumb', {'videoURL': videoURL});
    }
    return thumbnail;
  }

  static Future<Size?> getImageRegionInfo(String path) async {
    if (!Platform.isAndroid) return null;
    try {
      final result = await platform.invokeMapMethod<String, dynamic>('getImageRegionInfo', {'path': path});
      if (result == null) return null;
      return Size((result['width'] as num).toDouble(), (result['height'] as num).toDouble());
    } on PlatformException catch (error) {
      if (error.code == 'IMAGE_MEMORY_LIMIT') {
        throw const ImageMemoryException(
          'Native image metadata allocation exceeded available memory',
          isTransient: true,
        );
      }
      rethrow;
    }
  }

  static Future<Map<String, dynamic>> decodeImageRegion(
    String path, {
    required int left,
    required int top,
    required int right,
    required int bottom,
    required int sampleSize,
    required bool retainDecoder,
  }) async {
    final bytes = await platform.invokeMapMethod<String, dynamic>('decodeImageRegion', {
      'path': path,
      'left': left,
      'top': top,
      'right': right,
      'bottom': bottom,
      'sampleSize': sampleSize,
      'retainDecoder': retainDecoder,
    });
    if (bytes == null) throw StateError('No image region returned');
    return bytes;
  }

  static Future<void> releaseImageRegionDecoder(String path) async {
    await platform.invokeMethod<void>('releaseImageRegionDecoder', {'path': path});
  }

  static Future<String?> writeImage(
    dynamic imageData,
    String fileName,
    String mediaType,
    String fileExt,
    String? extPathOverride,
  ) async {
    String? result;
    try {
      result = await platform.invokeMethod('writeImage', {
        'imageData': imageData,
        'fileName': fileName,
        'mediaType': mediaType,
        'fileExt': fileExt,
        'extPathOverride': extPathOverride,
      });
    } catch (e) {
      log(e);
    }
    return result;
  }

  static Future<void> vibrate() async {
    if (SX.disableVibration.value) {
      return;
    }

    try {
      if (PlatformExt.isMobile) {
        await HapticFeedback.lightImpact();
      }
    } catch (e, s) {
      log(e, s: s);
    }
  }

  static Future<void> openLinkDefaultsSettings() async {
    if (Platform.isAndroid) {
      await platform.invokeMethod('openLinkDefaults');
    }
  }

  /// Sets the app launcher alias (Android only)
  /// Returns true if successful
  static Future<bool> setAppAlias(String alias) async {
    if (!Platform.isAndroid) return false;
    try {
      final currentAlias = await getCurrentAlias();
      log('setAppAlias start: requestedAlias=$alias currentAlias=$currentAlias');
      final result = await platform.invokeMethod('setAppAlias', {'alias': alias});
      log('setAppAlias native result: ${_encodeLogPayload(result)}');

      if (result is Map) {
        return result['success'] == true;
      }

      return result == true;
    } catch (e, s) {
      log('setAppAlias failed: $e', s: s);
      return false;
    }
  }

  /// Gets native diagnostics for Android app launcher aliases.
  static Future<Map<String, dynamic>> getAppAliasDiagnostics({String? alias}) async {
    if (!Platform.isAndroid) return {};
    try {
      final result = await platform.invokeMethod('getAppAliasDiagnostics', {'alias': alias});
      log('getAppAliasDiagnostics result: ${_encodeLogPayload(result)}');
      if (result is Map) {
        return Map<String, dynamic>.from(result);
      }
    } catch (e, s) {
      log('getAppAliasDiagnostics failed: $e', s: s);
    }
    return {};
  }

  /// Gets the currently active app alias (Android only)
  static Future<String> getCurrentAlias() async {
    if (!Platform.isAndroid) return 'loli_snatcher';
    try {
      return await platform.invokeMethod('getCurrentAlias') ?? 'loli_snatcher';
    } catch (e) {
      log(e);
      return 'loli_snatcher';
    }
  }

  /// Gets list of available aliases (Android only)
  static Future<List<String>> getAvailableAliases() async {
    if (!Platform.isAndroid) return ['loli_snatcher'];
    try {
      final result = await platform.invokeMethod('getAvailableAliases');
      return List<String>.from(result ?? ['loli_snatcher']);
    } catch (e) {
      log(e);
      return ['loli_snatcher'];
    }
  }

  static String _encodeLogPayload(Object? payload) {
    try {
      return const JsonEncoder.withIndent('  ').convert(payload);
    } catch (_) {
      return payload.toString();
    }
  }
}
