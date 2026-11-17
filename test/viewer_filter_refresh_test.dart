import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:lolisnatcher/src/boorus/booru_type.dart';
import 'package:lolisnatcher/src/data/booru.dart';
import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/settings/all_settings.dart';
import 'package:lolisnatcher/src/data/settings/settings_registry.dart';
import 'package:lolisnatcher/src/data/tag_filter.dart';
import 'package:lolisnatcher/src/handlers/booru_handler.dart';
import 'package:lolisnatcher/src/handlers/search_handler.dart';
import 'package:lolisnatcher/src/handlers/settings_handler.dart';
import 'package:lolisnatcher/src/handlers/tag_filter_handler.dart';
import 'package:lolisnatcher/src/handlers/tag_filter_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final source = Booru('Source', BooruType.Danbooru, '', 'https://source.example', '');
  late SearchHandler search;
  late TagFilterHandler filters;

  setUp(() async {
    if (SettingsRegistry.instance.isEmpty) registerAllSettings();
    SettingsHandler.register().booruList.value = [source];
    search = SearchHandler.register();
  });

  Future<void> initializeFilters() async {
    filters = TagFilterHandler.register(repository: _Repository());
    await filters.initialize();
  }

  tearDown(() async {
    await TagFilterHandler.unregister();
    search.tabs.clear();
    SearchHandler.unregister();
    SettingsHandler.unregister();
  });

  _Tab tab(int id, {int items = 1}) {
    final handler = _Handler(source);
    handler.fetched.addAll(List.generate(items, (index) => _item(id * 1000 + index)));
    return _Tab(handler);
  }

  testWidgets('opening a viewer among 17000 tabs refreshes only its handler', (tester) async {
    await initializeFilters();
    final tabs = List.generate(17000, tab);
    search.tabs.addAll(tabs);
    final viewer = tabs.first.handler;
    final stop = filters.watchHandler(viewer);
    await tester.pump(const Duration(milliseconds: 1));

    expect(viewer.refilters, 1);
    expect(viewer.filteredFetched, viewer.fetched);
    expect(tabs.skip(1).fold(0, (count, tab) => count + tab.handler.refilters), 0);
    expect(tabs.fold(0, (count, tab) => count + tab.reads), 0);
    stop();
  });

  testWidgets('rule changes refresh 17000 tabs with linear tab membership work', (tester) async {
    await initializeFilters();
    final tabs = List.generate(17000, tab);
    search.tabs.addAll(tabs);
    final now = DateTime.utc(2026, 11, 17);
    unawaited(
      filters.addRule(
        TagFilterRule(
          id: 'hide-cat',
          name: 'Hide cat',
          query: 'cat',
          effect: TagFilterEffect.hide,
          scope: const TagFilterScope.global(),
          enabled: true,
          createdAt: now,
          updatedAt: now,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 1));

    expect(tabs.every((tab) => tab.handler.refilters == 1), true);
    expect(tabs.every((tab) => tab.handler.fetched.length == 1), true);
    expect(tabs.every((tab) => tab.handler.filterEvaluationFor(tab.handler.fetched.single).isHidden), true);
    expect(tabs.every((tab) => tab.handler.filterHiddenItems.length == 1), true);
    expect(tabs.every((tab) => tab.handler.filteredFetched.isEmpty), true);
    final reads = tabs.fold(0, (count, tab) => count + tab.reads);
    expect(reads, lessThanOrEqualTo(tabs.length * 3), reason: 'Membership must not scan all tabs per handler/batch');
  });

  testWidgets('removing a tab during a filter batch cancels its publication', (tester) async {
    await initializeFilters();
    final first = tab(1, items: 300);
    final second = tab(2);
    search.tabs.addAll([first, second]);
    first.handler.beforeYield = () => search.tabs.remove(first);
    unawaited(filters.setHideAsBlur(enabled: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(first.handler.filteredFetched, isEmpty);
    expect(second.handler.filteredFetched, second.handler.fetched);
  });

  testWidgets('standalone viewers are refreshed and released work is cancelled', (tester) async {
    await initializeFilters();
    final standalone = tab(1, items: 300).handler;
    final stop = filters.watchHandler(standalone);
    standalone.beforeYield = stop;
    await tester.pump(const Duration(milliseconds: 1));
    expect(standalone.filteredFetched, isEmpty);

    final stopAgain = filters.watchHandler(standalone);
    await tester.pump(const Duration(milliseconds: 1));
    expect(standalone.filteredFetched, standalone.fetched);
    stopAgain();
  });

  testWidgets('opening another viewer during a rule refresh does not restart all tabs', (tester) async {
    await initializeFilters();
    final first = tab(1, items: 300);
    final second = tab(2);
    final standalone = tab(3).handler;
    search.tabs.addAll([first, second]);
    void Function()? stop;
    first.handler.beforeYield = () => stop = filters.watchHandler(standalone);
    unawaited(filters.setHideAsBlur(enabled: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(first.handler.refilters, 1);
    expect(second.handler.refilters, 1);
    expect(standalone.refilters, 1);
    for (final handler in [first.handler, second.handler, standalone]) {
      expect(handler.filteredFetched, handler.fetched);
    }
    stop?.call();
  });

  testWidgets('restore cancels pending viewer filtering and refreshes it on completion', (tester) async {
    await initializeFilters();
    final viewer = tab(1, items: 300).handler;
    final stop = filters.watchHandler(viewer);
    viewer.beforeYield = () => unawaited(filters.suspendForRestore());
    await tester.pump(const Duration(milliseconds: 1));
    expect(viewer.filteredFetched, isEmpty);
    filters.finishRestore();
    await tester.pump(const Duration(milliseconds: 1));
    expect(viewer.filteredFetched, viewer.fetched);
    stop();
  });

  testWidgets('opening and closing a viewer cannot cancel its tab rule refresh', (tester) async {
    await initializeFilters();
    final watched = tab(1, items: 300);
    search.tabs.add(watched);
    watched.handler.beforeYield = () {
      final stop = filters.watchHandler(watched.handler);
      Timer.run(stop);
    };
    unawaited(filters.setHideAsBlur(enabled: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));

    expect(watched.handler.filteredFetched, watched.handler.fetched);
    expect(watched.handler.refilters, 1);
  });
}

BooruItem _item(int id) => BooruItem.fromMap({
  'fileURL': 'https://source.example/$id.jpg',
  'sampleURL': '',
  'thumbnailURL': '',
  'postURL': 'https://source.example/posts/$id',
  'tags': ['cat'],
  'serverId': '$id',
});

class _Tab implements SearchTab {
  _Tab(this.handler);
  final _Handler handler;
  int reads = 0;
  @override
  BooruHandler get booruHandler {
    reads++;
    return handler;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Handler extends BooruHandler {
  _Handler(Booru source) : super(source, 20);
  int refilters = 0;
  void Function()? beforeYield;
  @override
  Future<void> refilterFetched({required bool Function() shouldCancel, bool forceRefresh = true}) {
    refilters++;
    return super.refilterFetched(shouldCancel: shouldCancel, forceRefresh: forceRefresh);
  }

  @override
  Booru sourceBooruFor(BooruItem item) {
    final callback = beforeYield;
    beforeYield = null;
    callback?.call();
    return super.sourceBooruFor(item);
  }
}

class _Repository implements FilterRepository {
  TagFilterConfiguration value = const TagFilterConfiguration();
  @override
  Future<TagFilterConfiguration> load() async => value;
  @override
  Future<void> save(TagFilterConfiguration configuration) async {
    value = configuration;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
