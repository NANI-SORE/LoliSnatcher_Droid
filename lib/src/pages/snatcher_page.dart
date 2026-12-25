import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import 'package:lolisnatcher/src/data/booru.dart';
import 'package:lolisnatcher/src/data/settings/setting_key.dart';
import 'package:lolisnatcher/src/downloads/contracts.dart';
import 'package:lolisnatcher/src/handlers/search_handler.dart';
import 'package:lolisnatcher/src/handlers/service_handler.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/snatch_handler.dart';
import 'package:lolisnatcher/src/services/get_perms.dart';
import 'package:lolisnatcher/src/widgets/common/settings_widgets.dart';
import 'package:lolisnatcher/src/widgets/common/storage_folder_text.dart';
import 'package:lolisnatcher/src/widgets/image/booru_favicon.dart';
import 'package:lolisnatcher/src/widgets/preview/tag_search_query_editor_page.dart';

class SnatcherPage extends StatefulWidget {
  const SnatcherPage({super.key});
  @override
  State<SnatcherPage> createState() => _SnatcherPageState();
}

class _PresetNameDialog extends StatefulWidget {
  const _PresetNameDialog({required this.initialName});
  final String initialName;
  @override
  State<_PresetNameDialog> createState() => _PresetNameDialogState();
}

class _PresetNameDialogState extends State<_PresetNameDialog> {
  late final name = TextEditingController(text: widget.initialName);
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.loc.downloadQueue.savePreset),
    content: TextField(
      controller: name,
      autofocus: true,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(labelText: context.loc.downloadQueue.presetName),
      onSubmitted: (value) {
        if (value.trim().isNotEmpty) Navigator.pop(context, value.trim());
      },
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(context.loc.downloadQueue.cancel)),
      ValueListenableBuilder(
        valueListenable: name,
        builder: (context, value, _) => FilledButton(
          onPressed: value.text.trim().isEmpty ? null : () => Navigator.pop(context, value.text.trim()),
          child: Text(context.loc.downloadQueue.save),
        ),
      ),
    ],
  );
}

class _SnatcherPageState extends State<SnatcherPage> {
  static const _delayStep = RateLimitPolicy.minimumDelayMs;
  static const _maxDelay = Duration.millisecondsPerHour;

  final handler = SnatchHandler.instance;
  final _form = GlobalKey<FormState>();
  final _options = ExpansibleController();
  final query = TextEditingController(), amount = TextEditingController(), delay = TextEditingController();
  final start = TextEditingController(text: '1');
  late Booru source;
  final Set<String> additional = {};
  List<Map<String, dynamic>> presets = [];
  String quality = 'Original', destination = '', error = '', presetName = '';
  bool overwrite = false, busy = false, _missingSource = false;
  bool _qualityEdited = false, _delayEdited = false, _amountEdited = false;
  String? presetId;
  int _loadGeneration = 0;

  List<Booru> get _additionalSources =>
      SettingsHandler.instance.booruList.where((s) => additional.contains(s.name) && s.name != source.name).toList();
  Iterable<String> get _missingAdditional =>
      additional.where((name) => !SettingsHandler.instance.booruList.any((s) => s.name == name));
  bool get supportsStart =>
      ![source, ..._additionalSources].any((s) => s.type?.isWorld == true || s.type?.isHydrus == true);

  // Older presets and source defaults can fall between steps. Round up so
  // loading them never shortens the configured wait.
  int _steppedDelay(int ms) => ((ms.clamp(_delayStep, _maxDelay) + _delayStep - 1) ~/ _delayStep) * _delayStep;
  String get _defaultDelay => _steppedDelay(SX.snatchCooldown.valueForBooru(source.name)).toString();

  void _sourceDefaults() {
    if (!_amountEdited) amount.text = SX.limit.valueForBooru(source.name).toString();
    if (!_delayEdited) delay.text = _defaultDelay;
    if (!_qualityEdited) quality = SX.snatchMode.valueForBooru(source.name).isSample ? 'Sample' : 'Original';
  }

  @override
  void initState() {
    super.initState();
    final search = SearchHandler.instance;
    final available = SettingsHandler.instance.booruList;
    source =
        available.where((s) => s.name == search.currentBooruOrNull?.name).firstOrNull ??
        available.firstOrNull ??
        Booru.unknown();
    query.text = search.currentTabOrNull?.tags ?? '';
    _sourceDefaults();
    unawaited(_load());
  }

  @override
  void dispose() {
    _options.dispose();
    for (final controller in [query, amount, delay, start]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    try {
      final saved = await (await handler.store).presets();
      final target = Platform.isIOS || SX.extPathOverride.value.isEmpty
          ? await ServiceHandler.getPicturesDir()
          : SX.extPathOverride.value;
      if (mounted && generation == _loadGeneration) {
        setState(() {
          presets = saved;
          destination = target;
        });
      }
    } catch (_) {
      if (mounted && generation == _loadGeneration) setState(() => error = context.loc.downloadQueue.settingsError);
    }
  }

  String? _delayError(String? text) {
    final ms = int.tryParse(text ?? '');
    if (ms != null && ms > _maxDelay) return context.loc.downloadQueue.delayMaximum;
    if (ms == null || ms < _delayStep || ms % _delayStep != 0) return context.loc.downloadQueue.delayStep;
    return null;
  }

  Map<String, dynamic> _preset() => {
    'query': query.text,
    'amount': amount.text,
    'delay': delay.text,
    'startPage': supportsStart ? start.text : '1',
    'sourceNames': [source.name, ...additional],
    'quality': quality,
    'overwrite': overwrite,
  };
  void _selectPreset(String id) {
    final row = presets.where((e) => e['id'] == id).firstOrNull;
    if (row == null) return;
    final data = downloadMap(row['payload']);
    final names = List<String>.from(data['sourceNames'] as List? ?? []);
    final match = SettingsHandler.instance.booruList.where((s) => s.name == names.firstOrNull).firstOrNull;
    setState(() {
      presetId = id;
      presetName = row['name'] as String;
      query.text = data['query'] as String? ?? '';
      amount.text = data['amount']?.toString() ?? '100';
      final savedDelay = num.tryParse(data['delay']?.toString() ?? '');
      delay.text = _steppedDelay(savedDelay != null && savedDelay.isFinite ? savedDelay.ceil() : 1000).toString();
      start.text = data['startPage']?.toString() ?? '1';
      quality = data['quality'] == 'Sample' ? 'Sample' : 'Original';
      overwrite = data['overwrite'] == true;
      _qualityEdited = _delayEdited = _amountEdited = true;
      additional
        ..clear()
        ..addAll(names.skip(1));
      _missingSource = match == null;
      if (match != null) source = match;
      error = _missingSource ? context.loc.downloadQueue.missingPresetSource : '';
    });
    unawaited(_load());
  }

  Future<void> _savePreset({bool asNew = false}) async {
    if (!_validate()) return;
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => _PresetNameDialog(initialName: asNew ? '' : presetName),
    );
    if (!mounted || chosen == null) return;
    setState(() => busy = true);
    try {
      final id = asNew ? const Uuid().v4() : presetId ?? const Uuid().v4();
      await handler.savePreset(id, chosen, _preset());
      if (mounted) {
        setState(() {
          presetId = id;
          presetName = chosen;
          error = '';
        });
      }
      await _load();
    } catch (_) {
      if (mounted) setState(() => error = context.loc.downloadQueue.presetError);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _presetAction(String value) async {
    if (value == '_save' || value == '_new') {
      await _savePreset(asNew: value == '_new');
      return;
    }
    if (value != '_delete') {
      _selectPreset(value);
      return;
    }
    if (presetId == null) return;
    setState(() => busy = true);
    try {
      await handler.deletePreset(presetId!);
      if (mounted) {
        setState(() {
          presetId = null;
          presetName = '';
        });
      }
      await _load();
    } catch (_) {
      if (mounted) setState(() => error = context.loc.downloadQueue.presetError);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  bool _validate() {
    if (_missingSource || !SettingsHandler.instance.booruList.any((s) => s.name == source.name)) {
      setState(() => error = context.loc.downloadQueue.sourceRequired);
      return false;
    }
    if (_missingAdditional.isNotEmpty) {
      _options.expand();
      setState(() => error = context.loc.downloadQueue.missingPresetSource);
      return false;
    }
    final first = int.tryParse(start.text);
    final count = int.tryParse(amount.text);
    final validOptions = (!supportsStart || first != null && first > 0) && _delayError(delay.text) == null;
    if (!validOptions) _options.expand();
    return (_form.currentState?.validate() ?? false) && count != null && count > 0 && validOptions;
  }

  Future<void> _enqueue() async {
    if (busy || !_validate()) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      if (!await setPermissions()) {
        if (mounted) setState(() => error = context.loc.downloadQueue.storageRequired);
        return;
      }
      await handler.searchSnatch(
        query.text.trim(),
        amount.text,
        int.parse(delay.text),
        source,
        useBatchDelay: _delayEdited,
        sources: [source, ..._additionalSources],
        startPage: supportsStart ? int.parse(start.text) : 1,
        quality: quality,
        overwrite: overwrite,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.loc.downloadQueue.batchAdded)));
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) setState(() => error = context.loc.downloadQueue.batchError);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _number(
    TextEditingController controller,
    String label, {
    bool isDelay = false,
    String Function()? resetText,
    ValueChanged<String>? onChanged,
  }) => SettingsTextInput(
    controller: controller,
    title: label,
    onlyInput: true,
    titleAsLabel: true,
    margin: EdgeInsets.zero,
    resetText: resetText ?? () => '1',
    numberButtons: true,
    alwaysShowNumberButtons: true,
    numberMin: isDelay ? _delayStep.toDouble() : 1,
    numberStep: isDelay ? _delayStep.toDouble() : 1,
    snapToStep: isDelay,
    numberMax: isDelay ? _maxDelay.toDouble() : 2147483647,
    onChanged: onChanged,
    onReset: isDelay
        ? () => setState(() {
            delay.text = _defaultDelay;
            _delayEdited = false;
          })
        : null,
    inputType: TextInputType.number,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    validator: isDelay
        ? _delayError
        : (text) => (int.tryParse(text ?? '') ?? 0) < 1 ? context.loc.downloadQueue.positiveNumber : null,
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: SettingsAppBar(
      title: context.loc.snatcher.title,
      actions: [
        PopupMenuButton<String>(
          enabled: !busy,
          tooltip: context.loc.downloadQueue.presets,
          icon: const Icon(Icons.bookmarks_outlined),
          onSelected: _presetAction,
          itemBuilder: (_) => [
            for (final preset in presets)
              CheckedPopupMenuItem(
                value: preset['id'] as String,
                checked: preset['id'] == presetId,
                child: Text(preset['name'] as String),
              ),
            if (presets.isNotEmpty) const PopupMenuDivider(),
            PopupMenuItem(
              value: '_save',
              child: Text(
                presetId == null ? context.loc.downloadQueue.savePreset : context.loc.downloadQueue.updatePreset,
              ),
            ),
            if (presetId != null) ...[
              PopupMenuItem(value: '_new', child: Text(context.loc.downloadQueue.saveAsPreset)),
              PopupMenuItem(value: '_delete', child: Text(context.loc.downloadQueue.deletePreset)),
            ],
          ],
        ),
      ],
    ),
    body: SafeArea(
      child: Form(
        key: _form,
        child: AbsorbPointer(
          absorbing: busy,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              if (presetId != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: InputChip(
                      avatar: const Icon(Icons.bookmark_outline, size: 16),
                      label: Text(presetName),
                      onDeleted: () => setState(() {
                        presetId = null;
                        presetName = '';
                      }),
                    ),
                  ),
                ),
              SettingsBooruDropdown(
                value: _missingSource ? null : source,
                title: context.loc.booru,
                drawBottomBorder: false,
                onChanged: (value) {
                  if (value == null) return;
                  setState(() {
                    source = value;
                    additional.remove(value.name);
                    start.text = '1';
                    _missingSource = false;
                    error = '';
                    _sourceDefaults();
                  });
                  unawaited(_load());
                },
              ),
              TagSearchBox(
                controller: query,
                title: context.loc.tags,
                hintText: context.loc.snatcher.enterTags,
                booru: source,
                allowMultipleTags: true,
                clearable: true,
                drawBottomBorder: false,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: _number(
                  amount,
                  context.loc.downloadQueue.postCount,
                  resetText: () => SX.limit.valueForBooru(source.name).toString(),
                  onChanged: (_) => _amountEdited = true,
                ),
              ),
              ExpansionTile(
                controller: _options,
                maintainState: true,
                title: Text(context.loc.downloadQueue.options),
                subtitle: Text(
                  '${quality == 'Sample' ? context.loc.downloadQueue.sample : context.loc.downloadQueue.original} · '
                  '${overwrite ? context.loc.downloadQueue.replace : context.loc.downloadQueue.skipExisting}',
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: DropdownButtonFormField<String>(
                      key: ValueKey(quality),
                      initialValue: quality,
                      decoration: InputDecoration(
                        labelText: context.loc.downloadQueue.quality,
                        border: const OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem(value: 'Original', child: Text(context.loc.downloadQueue.original)),
                        DropdownMenuItem(value: 'Sample', child: Text(context.loc.downloadQueue.sample)),
                      ],
                      onChanged: (value) => setState(() {
                        quality = value ?? 'Original';
                        _qualityEdited = true;
                      }),
                    ),
                  ),
                  SwitchListTile(
                    title: Text(context.loc.downloadQueue.replace),
                    value: overwrite,
                    onChanged: (value) => setState(() => overwrite = value),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Column(
                      spacing: 12,
                      children: [
                        if (supportsStart) _number(start, context.loc.downloadQueue.startingPage),
                        _number(
                          delay,
                          context.loc.snatcher.delayInMs,
                          isDelay: true,
                          resetText: () => _defaultDelay,
                          onChanged: (_) => _delayEdited = true,
                        ),
                      ],
                    ),
                  ),
                  if (SettingsHandler.instance.booruList.length > 1 || _missingAdditional.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.loc.downloadQueue.additionalSources,
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final name in _missingAdditional)
                                InputChip(
                                  avatar: const Icon(Icons.error_outline, size: 18),
                                  label: Text(name),
                                  tooltip: context.loc.downloadQueue.missingPresetSource,
                                  onDeleted: () => setState(() {
                                    additional.remove(name);
                                    error = '';
                                  }),
                                ),
                              for (final candidate in SettingsHandler.instance.booruList.where(
                                (s) => s.name != source.name,
                              ))
                                FilterChip(
                                  avatar: BooruFavicon(candidate, size: 18),
                                  label: Text(candidate.name ?? ''),
                                  selected: additional.contains(candidate.name),
                                  onSelected: (selected) => setState(() {
                                    if (selected) {
                                      additional.add(candidate.name ?? '');
                                    } else {
                                      additional.remove(candidate.name);
                                    }
                                    start.text = '1';
                                  }),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(context.loc.downloadQueue.destination),
                subtitle: SelectionArea(child: StorageFolderText(destination, photos: Platform.isIOS)),
              ),
            ],
          ),
        ),
      ),
    ),
    bottomNavigationBar: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: busy ? null : _enqueue,
                icon: busy
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.add),
                label: Text(busy ? context.loc.downloadQueue.adding : context.loc.downloadQueue.addToQueue),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
