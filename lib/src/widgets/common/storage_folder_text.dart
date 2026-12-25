import 'package:flutter/material.dart';

import 'package:path/path.dart' as p;

import 'package:lolisnatcher/gen/strings.g.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';

/// Formats the folder for display only. File operations keep the original URI.
class StorageFolderText extends StatelessWidget {
  const StorageFolderText(this.path, {this.photos = false, this.format, super.key});

  final String path;
  final bool photos;
  final String Function(String folder)? format;

  String? _label(BuildContext context) {
    final strings = context.loc.downloadQueue;
    if (photos) return strings.filesAndPhotos;
    if (path.isEmpty) return strings.loading;

    String trail(String root, String rest) => [root, ...rest.split('/').where((part) => part.isNotEmpty)].join(' › ');

    String? localStorage(String value) {
      final primary = RegExp(r'^/(?:storage/emulated/\d+|sdcard)(?:/|$)').firstMatch(value);
      if (primary != null) return trail(strings.internalStorage, value.substring(primary.end));
      final card = RegExp(r'^/storage/[a-fA-F0-9]{4}-[a-fA-F0-9]{4}(?:/|$)').firstMatch(value);
      if (card != null) return trail(strings.externalStorage, value.substring(card.end));
      return null;
    }

    if (!path.toLowerCase().startsWith('content:')) return localStorage(path) ?? p.normalize(path);
    final uri = Uri.tryParse(path);
    if (uri == null) return null;
    // Only the system storage provider defines volume:relative/path IDs.
    // Other providers use opaque identifiers, including account and cloud IDs.
    try {
      final parts = uri.pathSegments;
      if (parts.length < 2 || !const {'tree', 'document'}.contains(parts.first)) return null;
      final id = parts[1];
      if (uri.host == 'com.android.providers.downloads.documents') {
        if (id == 'downloads') return strings.downloads;
        if (id.startsWith('raw:')) return localStorage(id.substring(4));
      }
      if (uri.host != 'com.android.externalstorage.documents') return null;
      final separator = id.indexOf(':');
      if (separator <= 0) return null;
      final root = switch (id.substring(0, separator)) {
        'primary' => strings.internalStorage,
        'home' => strings.documents,
        _ => strings.externalStorage,
      };
      return trail(root, id.substring(separator + 1));
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget label(String value) => Text(format?.call(value) ?? value);
    final folder = _label(context);
    if (folder != null) return label(folder);
    return SafDisplayName(
      uri: path,
      directory: true,
      builder: (name) => label(name ?? context.loc.downloadQueue.selectedFolder),
    );
  }
}

/// Resolve the provider name once per URI, even while transfer progress updates.
class SafDisplayName extends StatefulWidget {
  const SafDisplayName({required this.uri, required this.directory, required this.builder, super.key});
  final String uri;
  final bool directory;
  final Widget Function(String? name) builder;

  @override
  State<SafDisplayName> createState() => _SafDisplayNameState();
}

class _SafDisplayNameState extends State<SafDisplayName> {
  late Future<String?> _name = _resolve();

  Future<String?> _resolve() => ServiceHandler.safDisplayName(widget.uri, directory: widget.directory);

  @override
  void didUpdateWidget(SafDisplayName oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri || oldWidget.directory != widget.directory) _name = _resolve();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _name,
    builder: (context, snapshot) {
      final name = snapshot.connectionState == ConnectionState.done ? snapshot.data?.trim() : null;
      return widget.builder(name == null || name.isEmpty || name.toLowerCase().startsWith('content:') ? null : name);
    },
  );
}
