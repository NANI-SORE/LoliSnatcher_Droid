import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/downloads/download_store.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/snatch_handler.dart';
import 'package:lolisnatcher/src/pages/settings/booru_page.dart';
import 'package:lolisnatcher/src/widgets/common/kaomoji.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_batch_tile.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_details.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_download_tile.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_empty_state.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_presentation.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_queue_controls.dart';
import 'package:lolisnatcher/src/widgets/drawers/downloads/dd_theme.dart';

/// Each drill-down owns its filters and scroll position. Returning from a
/// batch restores the list even when the batch has since finished.
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({this.filter, this.batchId, super.key});

  final DownloadFilter? filter;
  final String? batchId;

  static Future<void> open(BuildContext context, {DownloadFilter? filter, String? batchId}) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DownloadsPage(filter: filter, batchId: batchId),
        ),
      );

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  static const _pageSize = 20;
  final _handler = SnatchHandler.instance;
  final _scroll = ScrollController();
  late final VoidCallback _stopListening;
  late DownloadFilter? _filter = widget.filter ?? (_details ? null : DownloadFilter.queue);
  List<Map<String, dynamic>> _batches = const [];
  List<DownloadTask> _items = const [];
  int _page = 0, _generation = 0;
  bool _more = false, _loading = true, _reading = false, _again = false, _busy = false, _readError = false;

  bool get _details => widget.batchId != null;
  bool get _history => !_details && _filter!.isHistory;
  DownloadFilter? get _all => _details ? null : (_history ? .history : .queue);

  @override
  void initState() {
    super.initState();
    _stopListening = _handler.revision.addListener(() {
      if (mounted && ModalRoute.isCurrentOf(context) == true) unawaited(_load());
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    _stopListening();
    _scroll.dispose();
    super.dispose();
  }

  void _select(DownloadFilter? filter, {int page = 0}) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _generation++;
      _page = page;
      _filter = filter;
      _loading = true;
      _readError = false;
      _more = false;
      if (!_details) _batches = const [];
      _items = const [];
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    if (_reading) {
      _again = true;
      return;
    }
    _reading = true;
    final generation = _generation;
    final offset = _page * _pageSize;
    final filter = _filter;
    try {
      final store = await _handler.store;
      final batches = await store.batches(
        batchId: widget.batchId,
        filter: _details ? null : filter,
        includePreview: true,
        offset: _details ? 0 : offset,
        limit: _details ? 1 : _pageSize + 1,
      );
      final items = !_details || batches.isEmpty
          ? const <DownloadTask>[]
          : await store.tasks(batchId: widget.batchId, filter: filter, offset: offset, limit: _pageSize + 1);
      if (!mounted || generation != _generation) return;
      final length = _details ? items.length : batches.length;
      // A command or a background completion can remove the last row on this page.
      if (_page > 0 && length == 0) {
        _select(filter);
        return;
      }
      setState(() {
        _batches = batches.take(_pageSize).toList();
        _items = items.take(_pageSize).toList();
        _more = length > _pageSize;
        _loading = false;
        _readError = false;
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _readError = true;
        });
      }
    } finally {
      _reading = false;
      if (_again) {
        _again = false;
        unawaited(_load());
      }
    }
  }

  Future<void> _rowAction(String command, DownloadTask item) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _handler.command(command, taskId: item.id);
      await _load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.loc.downloadQueue.actionError)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showFile(BuildContext context, DownloadTask item) async {
    await DDDownloadDetails.show(context, item);
    await _load();
  }

  Future<void> _showBatch(String id) async {
    await DownloadsPage.open(context, batchId: id, filter: _filter == _all ? null : _filter);
    await _load();
  }

  Widget _filters() {
    final filters = <DownloadFilter?>[
      _all,
      if (!_history) ...[
        DownloadFilter.active,
        DownloadFilter.paused,
        DownloadFilter.attention,
      ],
      if (_history || _details) ...[
        DownloadFilter.saved,
        DownloadFilter.skipped,
        DownloadFilter.cancelled,
      ],
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Wrap(
        spacing: 8,
        children: [
          for (final filter in filters)
            ChoiceChip(
              label: Text(filterLabel(filter)),
              labelPadding: const EdgeInsets.symmetric(horizontal: 2),
              showCheckmark: false,
              selected: filter == _filter,
              onSelected: (_) => _select(filter),
            ),
        ],
      ),
    );
  }

  Widget _pager() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: context.loc.downloadQueue.previous,
          onPressed: _page == 0 ? null : () => _select(_filter, page: _page - 1),
          icon: const Icon(Icons.chevron_left),
        ),
        Text(context.loc.downloadQueue.page(page: _page + 1)),
        IconButton(
          tooltip: context.loc.downloadQueue.next,
          onPressed: !_more ? null : () => _select(_filter, page: _page + 1),
          icon: const Icon(Icons.chevron_right),
        ),
      ],
    ),
  );

  Widget _empty(Map<String, dynamic>? batch) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_readError) {
      return DDEmptyState(
        category: KaomojiCategory.dissatisfaction,
        message: context.loc.downloadQueue.readError,
        action: TextButton(onPressed: _load, child: Text(context.loc.downloadQueue.retryItem)),
      );
    }
    if (_details && batch == null) return DDEmptyState(message: context.loc.downloadQueue.batchMissing);
    if (_filter != _all) {
      return DDEmptyState(
        message: context.loc.downloadQueue.noMatches,
        action: TextButton(onPressed: () => _select(_all), child: Text(context.loc.downloadQueue.showAll)),
      );
    }
    if (batch != null) {
      return DDEmptyState(
        message: batchFinding(batch)
            ? context.loc.downloadQueue.discovering
            : context.loc.downloadQueue.noMatchingItems,
      );
    }
    return DDEmptyState(
      message: _history ? context.loc.downloadQueue.emptyHistory : context.loc.downloadQueue.emptyQueue,
      action: _history
          ? null
          : TextButton.icon(
              icon: const Icon(Icons.history),
              label: Text(context.loc.downloadQueue.history),
              onPressed: () => _select(.history),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final batch = _details ? _batches.firstOrNull : null;
    final empty = _details ? _items.isEmpty : _batches.isEmpty;
    final theme = downloadDrawerTheme(Theme.of(context));
    return Theme(
      data: theme,
      child: Scaffold(
        backgroundColor: theme.colorScheme.surface,
        appBar: AppBar(
          title: Text(_details ? context.loc.downloadQueue.batchDetails : context.loc.downloadQueue.downloads),
          actions: [
            if (batch != null || !_details && (!_history || _filter == _all && _batches.isNotEmpty))
              DDQueueControls(batch: batch, history: _history),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                children: [
                  if (!_details)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: SegmentedButton<bool>(
                        expandedInsets: EdgeInsets.zero,
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(
                            value: false,
                            icon: const Icon(Icons.downloading_outlined),
                            label: Text(context.loc.downloadQueue.queue),
                          ),
                          ButtonSegment(
                            value: true,
                            icon: const Icon(Icons.history),
                            label: Text(context.loc.downloadQueue.history),
                          ),
                        ],
                        selected: {_history},
                        onSelectionChanged: (value) => _select(value.single ? .history : .queue),
                      ),
                    ),
                  if (_busy) const LinearProgressIndicator(minHeight: 2),
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: _load,
                      child: CustomScrollView(
                        controller: _scroll,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          SliverList.list(
                            children: [
                              if (!_details && !_history || batch != null && batchPending(batch))
                                const DDExecutionStatus(),
                              if (_readError && !empty)
                                Text(
                                  context.loc.downloadQueue.readError,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: theme.colorScheme.error),
                                ),
                              if (batch != null) ...[
                                DDBatchTile(batch: batch),
                                if (batch['discoveryDone'] == 0 && batch['discoveryState'] == 'needsAction')
                                  ListTile(
                                    title: Text(downloadErrorText(batch['error'] as String?)),
                                    trailing: const Icon(Icons.settings_outlined),
                                    subtitle: Text(context.loc.downloadQueue.sourceSettings),
                                    onTap: () =>
                                        Navigator.of(context)
                                            .push(MaterialPageRoute<void>(builder: (_) => const BooruPage())),
                                  ),
                              ],
                              if (!_details || batch != null) _filters(),
                            ],
                          ),
                          if (empty)
                            SliverFillRemaining(hasScrollBody: false, child: _empty(batch))
                          else if (_details)
                            SliverList.separated(
                              itemCount: _items.length,
                              separatorBuilder: (_, _) => const Divider(height: 1, indent: 88),
                              itemBuilder: (context, index) {
                                final item = _items[index];
                                return DDDownloadTile(
                                  key: ValueKey(item.id),
                                  item: item,
                                  busy: _busy,
                                  onTap: () => _showFile(context, item),
                                  onAction: _rowAction,
                                );
                              },
                            )
                          else
                            SliverList.builder(
                              itemCount: _batches.length,
                              itemBuilder: (_, index) {
                                final row = _batches[index];
                                return DDBatchTile(
                                  batch: row,
                                  onTap: () => _showBatch(row['id'] as String),
                                );
                              },
                            ),
                          if (!empty && (_more || _page > 0)) SliverToBoxAdapter(child: _pager()),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
