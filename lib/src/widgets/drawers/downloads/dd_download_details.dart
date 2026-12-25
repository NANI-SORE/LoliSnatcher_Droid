import 'dart:async';

import 'package:flutter/material.dart';

import 'package:permission_handler/permission_handler.dart';

import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/downloads/download_opener.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/snatch_handler.dart';
import 'package:lolisnatcher/src/pages/settings/booru_edit_page.dart';
import 'package:lolisnatcher/src/pages/settings/booru_page.dart';
import 'package:lolisnatcher/src/services/get_perms.dart';
import 'package:lolisnatcher/src/utils/clipboard.dart';
import 'package:lolisnatcher/src/widgets/common/storage_folder_text.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_preview.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_tile.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_presentation.dart';

class DDDownloadDetails extends StatefulWidget {
  const DDDownloadDetails._({required this.item, required this.showBatch});
  final DownloadTask item;
  final bool showBatch;

  static Future<bool?> show(BuildContext context, DownloadTask item, {bool showBatch = false}) {
    return showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(maxWidth: 640, maxHeight: MediaQuery.sizeOf(context).height * .92),
      builder: (_) => DDDownloadDetails._(item: item, showBatch: showBatch),
    );
  }

  @override
  State<DDDownloadDetails> createState() => _DDDownloadDetailsState();
}

class _DDDownloadDetailsState extends State<DDDownloadDetails> {
  final _handler = SnatchHandler.instance;
  late DownloadTask item = widget.item;
  late final VoidCallback _stopListening;
  bool _reading = false, _again = false, _busy = false, _missing = false, _readError = false;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    _stopListening = _handler.revision.addListener(() => unawaited(_refresh()));
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _stopListening();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!mounted || _missing) return;
    if (_reading) {
      _again = true;
      return;
    }
    _reading = true;
    try {
      final current = await (await _handler.store).task(item.id);
      if (!mounted) return;
      setState(() {
        _missing = current == null;
        _readError = false;
        if (current != null) item = current;
      });
    } catch (_) {
      if (mounted) setState(() => _readError = true);
    } finally {
      _reading = false;
      if (_again) {
        _again = false;
        unawaited(_refresh());
      }
    }
  }

  Future<void> _act(String command) async {
    if (_busy || _missing) return;
    final strings = context.loc.downloadQueue;
    final failure = switch (command) {
      'openFile' => strings.openFileError,
      'openFolder' => strings.openFolderError,
      _ => strings.actionError,
    };
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      switch (command) {
        case 'openFile' || 'openFolder':
          final opened = await item.openDownload(folder: command == 'openFolder');
          if (!opened && mounted) setState(() => _actionError = failure);
          return;
        case 'source':
          final source = SettingsHandler.instance.booruList
              .where((e) => e.name == item.transfer.sourceName)
              .firstOrNull;
          await Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => source == null ? const BooruPage() : BooruEdit.edit(source)),
          );
        case 'storage':
          await setPermissions();
        case 'system':
          await openAppSettings();
        case 'photos':
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text(strings.photosRetryTitle),
              content: Text(strings.photosRetryWarning),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context, false), child: Text(strings.cancel)),
                FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(strings.exportAgain)),
              ],
            ),
          );
          if (confirmed == true) await _handler.retryPhotos(item.id);
        default:
          await _handler.command(command, taskId: item.id);
      }
      await _refresh();
    } catch (_) {
      if (mounted) setState(() => _actionError = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _actions() {
    final strings = context.loc.downloadQueue;
    final remedy = downloadRemedy(item);
    final primary = item.state.terminal
        ? (command: 'redownload', label: strings.redownload, icon: Icons.download_outlined)
        : remedy ?? downloadPrimaryAction(item);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (primary != null)
          FilledButton.icon(
            onPressed: _busy ? null : () => _act(primary.command),
            icon: _busy
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(primary.icon),
            label: Text(primary.label, textAlign: TextAlign.center),
          ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            if (remedy != null && remedy.command != 'photos')
              TextButton.icon(
                onPressed: _busy ? null : () => _act('retry'),
                icon: const Icon(Icons.refresh),
                label: Text(strings.retryItem),
              ),
            if (widget.showBatch)
              TextButton.icon(
                onPressed: () => Navigator.pop(context, true),
                icon: const Icon(Icons.list_alt_outlined),
                label: Text(strings.batchDetails),
              ),
            if (!item.state.terminal && item.state != .finalizing && item.stage != 'publishing')
              TextButton(
                onPressed: _busy ? null : () => _act('cancel'),
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                child: Text(strings.cancelDownload),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.loc.downloadQueue;
    final problem = !item.state.terminal && item.error != null ? downloadErrorText(item.error) : null;
    final message = switch (problem) {
      _ when _missing => strings.fileMissing,
      _ when _actionError != null => _actionError,
      _ when _readError => strings.readError,
      _ when problem == itemStateText(item) => null,
      _ => problem,
    };
    final compact = MediaQuery.sizeOf(context).width < 360 || MediaQuery.textScalerOf(context).scale(14) > 20;
    final updated = DateTime.fromMillisecondsSinceEpoch(item.updated);
    final VoidCallback? openFile = !_missing && item.canOpenFile ? () => _act('openFile') : null;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DDDownloadPreview(
          transfer: item.transfer,
          size: compact ? const Size(60, 76) : const Size(80, 96),
          builder: (thumbnail, tags) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (openFile == null)
                    thumbnail
                  else
                    Stack(
                      children: [
                        thumbnail,
                        Positioned.fill(
                          child: Material(
                            type: MaterialType.transparency,
                            child: Tooltip(
                              message: strings.openFile,
                              child: InkWell(borderRadius: BorderRadius.circular(10), onTap: openFile),
                            ),
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(width: 14),
                  Expanded(child: DDDownloadInfo(item: item, details: true)),
                  IconButton(
                    tooltip: strings.close,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              if (tags != null) Padding(padding: const EdgeInsets.only(top: 12), child: tags),
            ],
          ),
        ),
        if (message != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: 20),
        _FileLocation(
          item: item,
          compact: compact,
          openFile: openFile,
          openFolder: !_missing && item.canOpenFolder ? () => _act('openFolder') : null,
        ),
        const SizedBox(height: 12),
        if (item.updated > 0)
          _fact(
            Icons.schedule,
            strings.lastUpdated,
            '${MaterialLocalizations.of(context).formatCompactDate(updated)} · ${TimeOfDay.fromDateTime(updated).format(context)}',
          ),
        _fact(Icons.timer_outlined, strings.delay, strings.delayValue(ms: item.transfer.cooldownMs)),
        if (item.attempts > 1 || item.state == .failed || item.state == .needsAction)
          _fact(Icons.refresh, strings.attempts, '${item.attempts} / 5'),
        if (problem != null) _fact(Icons.info_outline, strings.errorCode, item.error!),
        if (item.transfer.writeJson) _fact(Icons.data_object, strings.metadata, context.loc.yes),
        const SizedBox(height: 12),
      ],
    );
    final actions = _missing ? const SizedBox.shrink() : _actions();
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Let the entire sheet scroll when the controls could fill the viewport.
            if (constraints.maxHeight < 420 || MediaQuery.textScalerOf(context).scale(14) > 20) {
              return SingleChildScrollView(
                child: Column(mainAxisSize: MainAxisSize.min, children: [body, actions]),
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: SingleChildScrollView(child: body)),
                actions,
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _fact(IconData icon, String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Text(value, textAlign: TextAlign.end, style: theme.textTheme.labelLarge),
            ),
          ),
        ],
      ),
    );
  }
}

class _FileLocation extends StatelessWidget {
  const _FileLocation({required this.item, required this.compact, required this.openFile, required this.openFolder});
  final DownloadTask item;
  final bool compact;
  final VoidCallback? openFile;
  final VoidCallback? openFolder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final strings = context.loc.downloadQueue;
    final destination = item.transfer.destination;
    final renamed = item.warning == 'providerRenamed' && item.state == .completed;
    final result = item.result;

    Widget label(String text, String? action) {
      if (action == null) return Text(text, style: theme.textTheme.labelMedium);
      final color = theme.colorScheme.primary;
      return Row(
        children: [
          Flexible(
            child: Text(
              text,
              semanticsLabel: action,
              style: theme.textTheme.labelMedium?.copyWith(color: color),
            ),
          ),
          const SizedBox(width: 4),
          Icon(Icons.open_in_new, size: 14, color: color),
        ],
      );
    }

    Widget filename(String? actualName) {
      final name = actualName ?? item.transfer.filename;
      return ListTile(
        onTap: openFile,
        leading: compact ? null : const Icon(Icons.insert_drive_file_outlined),
        title: label(strings.file, openFile == null ? null : strings.openFile),
        subtitle: Text(name, style: theme.textTheme.bodyMedium),
        trailing: IconButton(
          tooltip: strings.copyFilename,
          icon: const Icon(Icons.copy_outlined, size: 20),
          onPressed: () => ClipboardUtils.copyTextToClipboard(name, subtitle: ''),
        ),
      );
    }

    return Material(
      color: theme.colorScheme.onSurface.withValues(alpha: .05),
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      // Keep selection outside the tiles so a tap on the text reaches onTap.
      child: SelectionArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (renamed && result != null && destination.isSaf)
              SafDisplayName(uri: result, directory: false, builder: filename)
            else
              filename(null),
            if (renamed)
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: Text(strings.providerRenamed)),
            Divider(height: 1, indent: compact ? 16 : 56, endIndent: 16),
            ListTile(
              onTap: openFolder,
              leading: compact ? null : const Icon(Icons.folder_outlined),
              title: label(strings.destination, openFolder == null ? null : strings.openFolder),
              subtitle: StorageFolderText(destination.path, photos: destination.photos),
            ),
          ],
        ),
      ),
    );
  }
}
