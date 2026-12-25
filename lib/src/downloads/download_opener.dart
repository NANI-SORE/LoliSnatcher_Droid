import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/services/ios_storage.dart';

/// Open only the local copy recorded by this task, never the download URL.
extension DownloadOpener on DownloadTask {
  bool get _saved => state == DownloadState.completed || state == DownloadState.skipped;

  bool get canOpenFolder =>
      _saved &&
      transfer.destination.path.isNotEmpty &&
      !Platform.isIOS &&
      (Platform.isAndroid || !transfer.destination.isSaf);

  bool get canOpenFile {
    final name = transfer.filename;
    if (!_saved || name.isEmpty || name == '.' || name == '..' || p.basename(name) != name) return false;
    if (Platform.isAndroid) return true;
    if (transfer.destination.isSaf) return false;
    if (Platform.isIOS) return true;
    // Desktop shells also launch executables. Limit file associations to the
    // media formats supported by the app.
    final type = MediaType.fromExtension(p.extension(name).toLowerCase().replaceFirst('.', ''));
    return type.isImageOrAnimation || type.isVideo;
  }

  Future<bool> openDownload({required bool folder}) async {
    if (folder ? !canOpenFolder : !canOpenFile) return false;
    final path = transfer.destination.path;
    if (Platform.isAndroid) {
      return await ServiceHandler.platform.invokeMethod<bool>('openDownload', {
            'directory': path,
            if (!folder) 'filename': transfer.filename,
            if (!folder && transfer.destination.isSaf) 'document': result,
          }) ??
          false;
    }
    if (Platform.isIOS) {
      // The app container can move between installs and updates.
      final downloads = (await IOSStorage.initialize()).downloads;
      final file = File(p.join(downloads.path, transfer.filename));
      if (!await file.exists()) return false;
      return await ServiceHandler.platform.invokeMethod<bool>('openDownload', {'path': file.path}) ?? false;
    }
    if (!p.isAbsolute(path)) return false;
    final target = folder ? path : p.join(path, transfer.filename);
    final type = await FileSystemEntity.type(target, followLinks: false);
    if (type != (folder ? FileSystemEntityType.directory : FileSystemEntityType.file)) return false;
    return launchUrl(Uri.file(target), mode: LaunchMode.externalApplication);
  }
}
