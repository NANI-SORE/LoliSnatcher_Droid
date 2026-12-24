import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:lolisnatcher/src/utils/extensions.dart';

import 'package:sqflite/sqflite.dart';

import 'package:lolisnatcher/src/data/booru_item.dart';
import 'package:lolisnatcher/src/data/constants.dart';
import 'package:lolisnatcher/src/data/history_item.dart';
import 'package:lolisnatcher/src/data/pinned_tag.dart';
import 'package:lolisnatcher/src/data/tag.dart';
import 'package:lolisnatcher/src/utils/logger.dart';
import 'package:lolisnatcher/src/utils/tools.dart';

///////////////////////////////////////////////////////////////
/// WARNING:
/// On desktop releases you need to add sqlite3.dll for windows and have sqlite3 installed for linux
/// https://www.sqlite.org/download.html
/// https://archlinux.org/packages/core/x86_64/sqlite/
/// https://pub.dev/packages/sqflite_common_ffi
///////////////////////////////////////////////////////////////

enum BooruUpdateMode { local, urlUpdate, sync, download }

class DBHandler {
  DBHandler();
  Database? db;
  bool get isOpen => db?.isOpen == true;

  Future<void> closeDb() async {
    await db?.close();
    db = null;
  }

  /// Connects to the database file and create the database if the tables dont exist
  Future<bool> dbConnect(
    String path, {
    ValueChanged<String>? onStatusUpdate,
  }) async {
    if (PlatformExt.isMobile) {
      db = await openDatabase(
        '${path}store.db',
        version: 1,
        singleInstance: false,
        onConfigure: (db) async {
          try {
            await db.rawQuery('PRAGMA journal_mode=WAL;');
          } catch (e, s) {
            Logger.Inst().log(
              e.toString(),
              'DBHandler',
              'dbConnect',
              LogTypes.exception,
              s: s,
            );
          }
        },
      );
    } else if (Platform.isWindows || Platform.isLinux) {
      db = await databaseFactory.openDatabase('${path}store.db');
    }
    await updateTable();
    await fixBooruItems(onStatusUpdate);
    await deleteUntracked();
    return true;
  }

  Future<bool> updateTable() async {
    await db?.execute(
      'CREATE TABLE IF NOT EXISTS BooruItem '
      '(id INTEGER PRIMARY KEY, '
      'thumbnailURL TEXT, '
      'sampleURL TEXT, '
      'fileURL TEXT, '
      'postURL TEXT, '
      'mediaType TEXT, '
      'isSnatched INTEGER, '
      'isFavourite INTEGER, '
      'serverId TEXT, '
      'savedFileName TEXT '
      ')',
    );
    await db?.execute(
      'CREATE TABLE IF NOT EXISTS Tag ( '
      'id INTEGER PRIMARY KEY, '
      'name TEXT '
      'tagType TEXT '
      'updatedAt INTEGER '
      ')',
    );
    await db?.execute(
      'CREATE TABLE IF NOT EXISTS ImageTag ( '
      'tagID INTEGER, '
      'booruItemID INTEGER '
      ')',
    );
    await db?.execute(
      'CREATE TABLE IF NOT EXISTS SearchHistory ( '
      'id INTEGER PRIMARY KEY, '
      'booruType TEXT, '
      'booruName TEXT, '
      'searchText TEXT, '
      'isFavourite INTEGER, '
      'timestamp TEXT DEFAULT CURRENT_TIMESTAMP '
      ')',
    );
    await db?.execute(
      'CREATE TABLE IF NOT EXISTS TabRestore ( '
      'id INTEGER PRIMARY KEY, '
      'restore TEXT '
      ')',
    );
    await db?.execute(
      'CREATE TABLE IF NOT EXISTS PinnedTag ( '
      'id INTEGER PRIMARY KEY, '
      'tagName TEXT NOT NULL, '
      'booruType TEXT, '
      'booruName TEXT, '
      'pinnedAt INTEGER NOT NULL, '
      'sortOrder INTEGER DEFAULT 0, '
      'label TEXT '
      ')',
    );
    try {
      // Server IDs are nullable for older saved posts.
      if (!await columnExists('BooruItem', 'serverId')) {
        await db?.execute('ALTER TABLE BooruItem ADD COLUMN serverId TEXT;');
      }
      if (!await columnExists('SearchHistory', 'isFavourite')) {
        await db?.execute('ALTER TABLE SearchHistory ADD COLUMN isFavourite INTEGER;');
      }
      if (!await columnExists('Tag', 'tagType')) {
        await db?.execute('ALTER TABLE Tag ADD COLUMN tagType TEXT;');
      }
      if (!await columnExists('Tag', 'updatedAt')) {
        await db?.execute('ALTER TABLE Tag ADD COLUMN updatedAt INTEGER;');
      }
      if (!await columnExists('BooruItem', 'savedFileName')) {
        await db?.execute('ALTER TABLE BooruItem ADD COLUMN savedFileName TEXT;');
      }
    } catch (e, s) {
      Logger.Inst().log(
        'Error updating table',
        'DBHandler',
        'updateTable',
        LogTypes.exception,
        s: s,
      );
    }
    return true;
  }

  Future<bool> columnExists(String tableName, String columnName) async {
    final List<Map<String, Object?>>? result = await db?.rawQuery(
      "SELECT COUNT(*) AS count FROM pragma_table_info('$tableName') WHERE name='$columnName'",
    );
    if (result != null && result.isNotEmpty) {
      if ((result[0]['count'] ?? 0) == 1) {
        return true;
      }
    }
    return false;
  }

  Future<bool> createIndexes({VoidCallback? onCreate}) async {
    final database = db;
    if (database == null) return false;
    const indexes = {
      'BooruItem_postURL_index': 'BooruItem (postURL)',
      'Tag_name_index': 'Tag (name)',
      'ImageTag_tagID_index': 'ImageTag (tagID)',
      'ImageTag_booruItemID_index': 'ImageTag (booruItemID)',
      'BooruItem_fav_id_idx': 'BooruItem(id) WHERE isFavourite = 1',
      'BooruItem_snatched_id_idx': 'BooruItem(id) WHERE isSnatched = 1',
    };
    final timer = Stopwatch()..start();
    Logger.Inst().log('Checking database indexes', 'DBHandler', 'createIndexes', LogTypes.settingsLoad);
    final before = await database.rawQuery("SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name");
    final existing = before.map((row) => row['name']! as String).toSet();
    final missing = indexes.entries.where((entry) => !existing.contains(entry.key)).toList();
    Logger.Inst().log(
      'Database indexes before: ${existing.join(', ')}; missing: ${missing.map((entry) => entry.key).join(', ')}; '
          'check took ${timer.elapsedMilliseconds}ms',
      'DBHandler',
      'createIndexes',
      LogTypes.settingsLoad,
    );
    if (missing.isNotEmpty) onCreate?.call();
    for (final index in missing) {
      final createTimer = Stopwatch()..start();
      Logger.Inst().log('Creating index ${index.key}', 'DBHandler', 'createIndexes', LogTypes.settingsLoad);
      await database.execute('CREATE INDEX IF NOT EXISTS ${index.key} ON ${index.value};');
      Logger.Inst().log(
        'Index ${index.key} ready in ${createTimer.elapsedMilliseconds}ms',
        'DBHandler',
        'createIndexes',
        LogTypes.settingsLoad,
      );
    }
    final after = missing.isEmpty
        ? before
        : await database.rawQuery("SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name");
    Logger.Inst().log(
      'Database indexes after: ${after.map((row) => row['name']).join(', ')}; total ${timer.elapsedMilliseconds}ms',
      'DBHandler',
      'createIndexes',
      LogTypes.settingsLoad,
    );
    return true;
  }

  Future<bool> dropIndexes() async {
    await db?.execute('DROP INDEX IF EXISTS BooruItem_postURL_index;');
    await db?.execute('DROP INDEX IF EXISTS ImageTag_tagID_index;');
    await db?.execute('DROP INDEX IF EXISTS ImageTag_booruItemID_index;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_isSnatched_index;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_isFavourite_index;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_fileURL_index;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_id_index;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_fileURL_isFavourite_isSnatched_index;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_fav_id_idx;');
    await db?.execute('DROP INDEX IF EXISTS BooruItem_snatched_id_idx;');
    await db?.execute('DROP INDEX IF EXISTS Tag_name_index;');
    await db?.execute('DROP INDEX IF EXISTS Tag_id_index;');
    return true;
  }

  /// Inserts a new booruItem or updates the isSnatched and isFavourite values of an existing BooruItem in the database
  Future<String?> updateBooruItem(BooruItem item, BooruUpdateMode mode) async {
    Logger.Inst().log(
      'updateBooruItem called fileURL is: ${item.fileURL}',
      'DBHandler',
      'updateBooruItem',
      LogTypes.booruHandlerInfo,
    );
    String? itemID = await getItemID(item.postURL);
    String resultStr = '';
    if (itemID == null || itemID.isEmpty) {
      final result = await db?.rawInsert(
        'INSERT INTO BooruItem(thumbnailURL, sampleURL, fileURL, postURL, mediaType, isSnatched, isFavourite, serverId, savedFileName) VALUES(?,?,?,?,?,?,?,?,?)',
        [
          item.thumbnailURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
          item.sampleURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
          item.fileURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
          item.postURL,
          item.mediaType.toJson(),
          Tools.boolToInt(item.isSnatched.value == true),
          Tools.boolToInt(mode != BooruUpdateMode.download && item.isFavourite.value == true),
          item.serverId,
          item.savedFileName,
        ],
      );
      itemID = result?.toString();
      await updateTags(item.tagsList.map((t) => t.fullString).toList(), itemID);
      resultStr = 'Inserted';
    } else if (mode == BooruUpdateMode.download) {
      // Only a favourite action owns isFavourite, including concurrent toggles.
      await db?.rawUpdate(
        'UPDATE BooruItem SET isSnatched = 1, serverId = COALESCE(?, serverId), savedFileName = COALESCE(?, savedFileName) WHERE id = ?',
        [item.serverId, item.savedFileName, itemID],
      );
      resultStr = 'Updated';
    } else if (mode == BooruUpdateMode.local) {
      await db?.rawUpdate(
        'UPDATE BooruItem SET isSnatched = ?, isFavourite = ?, serverId = COALESCE(?, serverId), savedFileName = COALESCE(?, savedFileName) WHERE id = ?',
        [
          Tools.boolToInt(item.isSnatched.value == true),
          Tools.boolToInt(item.isFavourite.value == true),
          item.serverId,
          item.savedFileName,
          itemID,
        ],
      );
      resultStr = 'Updated';
    } else if (mode == BooruUpdateMode.urlUpdate) {
      await db?.rawUpdate(
        'UPDATE BooruItem SET thumbnailURL = ?,sampleURL = ?,fileURL = ?, serverId = COALESCE(?, serverId), savedFileName = COALESCE(?, savedFileName) WHERE id = ?',
        [
          item.thumbnailURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
          item.sampleURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
          item.fileURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
          item.serverId,
          item.savedFileName,
          itemID,
        ],
      );
      resultStr = 'Updated Urls';
    } else {
      await db?.rawUpdate(
        'UPDATE BooruItem SET isFavourite = MAX(COALESCE(isFavourite, 0), ?), '
        "isSnatched = MAX(COALESCE(isSnatched, 0), ?), serverId = COALESCE(NULLIF(serverId, ''), ?), savedFileName = COALESCE(NULLIF(savedFileName, ''), ?) WHERE id = ?",
        [
          Tools.boolToInt(item.isFavourite.value == true),
          Tools.boolToInt(item.isSnatched.value == true),
          item.serverId,
          item.savedFileName,
          itemID,
        ],
      );
      resultStr = 'Already Exists';
    }
    await deleteUntracked();
    return resultStr;
  }

  Future<Map<String, int>> updateMultipleBooruItems(List<BooruItem> items, BooruUpdateMode mode) async {
    // TODO rewrite using batch
    final List<String> itemIDs = await getItemIDs(items.map((item) => item.postURL).toList());

    final knownIds = <String, String>{
      for (var index = 0; index < items.length; index++)
        if (itemIDs[index].isNotEmpty) items[index].postURL: itemIDs[index],
    };
    int saved = 0, exist = 0;
    for (final BooruItem item in items) {
      String? itemID = knownIds[item.postURL];

      if (itemID == null || itemID.isEmpty) {
        final result = await db?.rawInsert(
          'INSERT INTO BooruItem(thumbnailURL, sampleURL, fileURL, postURL, mediaType, isSnatched, isFavourite, serverId, savedFileName) VALUES(?,?,?,?,?,?,?,?,?)',
          [
            item.thumbnailURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
            item.sampleURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
            item.fileURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
            item.postURL,
            item.mediaType.toJson(),
            Tools.boolToInt(item.isSnatched.value == true),
            Tools.boolToInt(item.isFavourite.value == true),
            item.serverId,
            item.savedFileName,
          ],
        );
        itemID = result?.toString();
        if (itemID != null) knownIds[item.postURL] = itemID;
        await updateTags(item.tagsList.map((t) => t.fullString).toList(), itemID);
        saved++;
      } else if (mode == BooruUpdateMode.local) {
        await db?.rawUpdate(
          'UPDATE BooruItem SET isSnatched = ?, isFavourite = ?, serverId = COALESCE(?, serverId), savedFileName = COALESCE(?, savedFileName) WHERE id = ?',
          [
            Tools.boolToInt(item.isSnatched.value == true),
            Tools.boolToInt(item.isFavourite.value == true),
            item.serverId,
            item.savedFileName,
            itemID,
          ],
        );
      } else if (mode == BooruUpdateMode.urlUpdate) {
        await db?.rawUpdate(
          'UPDATE BooruItem SET thumbnailURL = ?,sampleURL = ?,fileURL = ?, serverId = COALESCE(?, serverId), savedFileName = COALESCE(?, savedFileName) WHERE id = ?',
          [
            item.thumbnailURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
            item.sampleURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
            item.fileURL.replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/'),
            item.serverId,
            item.savedFileName,
            itemID,
          ],
        );
      } else {
        // Sync merges flags; importing favourites must never clear downloads.
        await db?.rawUpdate(
          'UPDATE BooruItem SET isFavourite = MAX(COALESCE(isFavourite, 0), ?), '
          "isSnatched = MAX(COALESCE(isSnatched, 0), ?), serverId = COALESCE(NULLIF(serverId, ''), ?), savedFileName = COALESCE(NULLIF(savedFileName, ''), ?) WHERE id = ?",
          [
            Tools.boolToInt(item.isFavourite.value == true),
            Tools.boolToInt(item.isSnatched.value == true),
            item.serverId,
            item.savedFileName,
            itemID,
          ],
        );
        exist++;
      }
      await Future.delayed(const Duration(milliseconds: 1));
    }
    await deleteUntracked();

    return {'saved': saved, 'exist': exist};
  }

  /// Streams a library backup in bounded transactions, preserving existing flags
  /// and tag metadata. Lookup indexes are temporary when indexing is disabled.
  Future<void> importBooruItems(
    Stream<BooruItem> items, {
    required bool keepIndexes,
    ValueChanged<int>? onProgress,
    VoidCallback? onCleanup,
  }) async {
    final database = db;
    if (database == null) throw StateError('The database is not open');
    const indexes = {
      'BooruItem_postURL_index': 'BooruItem (postURL)',
      'Tag_name_index': 'Tag (name)',
    };
    final createdIndexes = <String>[];
    try {
      for (final index in indexes.entries) {
        final existing = await database.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name = ?",
          [index.key],
        );
        if (existing.isEmpty) {
          await database.execute('CREATE INDEX IF NOT EXISTS ${index.key} ON ${index.value}');
          createdIndexes.add(index.key);
        }
      }
      final chunk = <BooruItem>[];
      var imported = 0;
      onProgress?.call(imported);
      await for (final item in items) {
        chunk.add(item);
        if (chunk.length == 250) {
          await database.transaction((txn) => _importBooruItemsBatch(txn, chunk));
          imported += chunk.length;
          onProgress?.call(imported);
          chunk.clear();
          await Future<void>.delayed(Duration.zero);
        }
      }
      if (chunk.isNotEmpty) {
        await database.transaction((txn) => _importBooruItemsBatch(txn, chunk));
        imported += chunk.length;
        onProgress?.call(imported);
      }
      // Sync only adds flags, so there is no need to scan the growing library
      // after every chunk. Remove any untracked records once, at the end.
      onCleanup?.call();
      await deleteUntracked();
    } finally {
      if (!keepIndexes) {
        for (final name in createdIndexes) {
          await database.execute('DROP INDEX IF EXISTS $name');
        }
      }
    }
  }

  Future<void> _importBooruItemsBatch(Transaction txn, List<BooruItem> items) async {
    final urls = items.map((item) => item.postURL).toSet().toList();
    final existing = await txn.rawQuery(
      'SELECT id, postURL FROM BooruItem WHERE postURL IN (${List.filled(urls.length, '?').join(',')})',
      urls,
    );
    final itemIds = {for (final row in existing) row['postURL']! as String: row['id']! as int};
    final newItems = <String, BooruItem>{};
    for (final item in items) {
      if (!itemIds.containsKey(item.postURL)) newItems.putIfAbsent(item.postURL, () => item);
    }
    final insertItems = txn.batch();
    final duplicateSlash = RegExp('(?<!https?:)//');
    for (final item in newItems.values) {
      insertItems.rawInsert(
        'INSERT INTO BooruItem(thumbnailURL, sampleURL, fileURL, postURL, mediaType, isSnatched, isFavourite) '
        'VALUES(?,?,?,?,?,?,?)',
        [
          item.thumbnailURL.replaceFirstMapped(duplicateSlash, (m) => '/'),
          item.sampleURL.replaceFirstMapped(duplicateSlash, (m) => '/'),
          item.fileURL.replaceFirstMapped(duplicateSlash, (m) => '/'),
          item.postURL,
          item.mediaType.toJson(),
          Tools.boolToInt(item.isSnatched.value == true),
          Tools.boolToInt(item.isFavourite.value == true),
        ],
      );
    }
    final insertedItems = await insertItems.commit();
    var itemIndex = 0;
    for (final url in newItems.keys) {
      itemIds[url] = insertedItems[itemIndex++]! as int;
    }

    // Resolve each distinct tag once per chunk, rather than one query per link.
    final names = newItems.values.expand((item) => item.tagsList.map((tag) => tag.fullString)).toSet().toList();
    final tagIds = <String, int>{};
    for (var start = 0; start < names.length; start += 400) {
      final chunk = names.sublist(start, min(start + 400, names.length));
      final rows = await txn.rawQuery(
        'SELECT id, name FROM Tag WHERE name IN (${List.filled(chunk.length, '?').join(',')}) ORDER BY id',
        chunk,
      );
      for (final row in rows) {
        tagIds.putIfAbsent(row['name']! as String, () => row['id']! as int);
      }
      final missing = chunk.where((name) => !tagIds.containsKey(name)).toList();
      final insertTags = txn.batch();
      for (final name in missing) {
        insertTags.rawInsert('INSERT INTO Tag(name) VALUES(?)', [name]);
      }
      final insertedTags = await insertTags.commit();
      for (var index = 0; index < missing.length; index++) {
        tagIds[missing[index]] = insertedTags[index]! as int;
      }
    }

    var updates = txn.batch();
    var pending = 0;
    for (final item in newItems.values) {
      for (final tag in item.tagsList) {
        updates.rawInsert('INSERT INTO ImageTag(tagID, booruItemID) VALUES(?,?)', [
          tagIds[tag.fullString],
          itemIds[item.postURL],
        ]);
        if (++pending == 500) {
          await updates.commit(noResult: true);
          updates = txn.batch();
          pending = 0;
        }
      }
    }
    // Apply every occurrence so duplicates in the same chunk also merge flags.
    for (final item in items) {
      updates.rawUpdate(
        'UPDATE BooruItem SET isFavourite = MAX(COALESCE(isFavourite, 0), ?), '
        "isSnatched = MAX(COALESCE(isSnatched, 0), ?), serverId = COALESCE(NULLIF(serverId, ''), ?), savedFileName = COALESCE(NULLIF(savedFileName, ''), ?) WHERE id = ?",
        [
          Tools.boolToInt(item.isFavourite.value == true),
          Tools.boolToInt(item.isSnatched.value == true),
          item.serverId,
          item.savedFileName,
          itemIds[item.postURL],
        ],
      );
    }
    await updates.commit(noResult: true);
  }

  // Match old Hydrus records without storing the access key in new post IDs.
  String _postColumn(Iterable<String> urls) => urls.any(BooruItem.isHydrusPost)
      ? """
          CASE WHEN instr(postURL, '/get_files/file_metadata?file_ids=[') > 0
            AND instr(postURL, '&Hydrus-Client-API-Access-Key=') > 0
          THEN substr(postURL, 1, instr(postURL, '&Hydrus-Client-API-Access-Key=') - 1)
          ELSE postURL END"""
      : 'postURL';

  /// Gets a BooruItem id from the database based on a post URL.
  Future<String?> getItemID(String postURL) async {
    List? result;
    result = await db?.rawQuery('SELECT id FROM BooruItem WHERE ${_postColumn([postURL])} = ?', [
      BooruItem.postIdentity(postURL),
    ]);

    if (result != null && result.isNotEmpty) {
      return result.first['id'].toString();
    } else {
      return null;
    }
  }

  Future<List<String>> getItemIDs(List<String> postURLs) async {
    final ids = <String, String>{};
    final unique = postURLs.toSet().toList();
    for (var start = 0; start < unique.length; start += 400) {
      final chunk = unique.sublist(start, min(start + 400, unique.length));
      final rows =
          await db?.rawQuery(
            'SELECT id, postURL FROM BooruItem WHERE postURL IN (${List.filled(chunk.length, '?').join(',')})',
            chunk,
          ) ??
          [];
      for (final row in rows) {
        ids[row['postURL']! as String] = row['id'].toString();
      }
    }
    return postURLs.map((url) => ids[url] ?? '').toList();
  }

  Future<List<BooruItem>> getSankakuItems({
    String search = '',
    bool idol = false,
  }) async {
    final String postURLCondition = idol
        ? "postURL like '%idol.sankakucomplex%'"
        : "(postURL like '%chan.sankakucomplex%' OR postURL like '%sankaku.app%')";
    final String aliasedPostURLCondition = idol
        ? "bi.postURL like '%idol.sankakucomplex%'"
        : "(bi.postURL like '%chan.sankakucomplex%' OR bi.postURL like '%sankaku.app%')";

    if (search.isNotEmpty) {
      final items = await searchDB(
        search,
        '0',
        '1000000',
        customConditions: [aliasedPostURLCondition],
      );
      for (final item in items) {
        item.isSnatched.value = false;
      }
      return items;
    }

    final List? result = await db?.rawQuery(
      'SELECT BooruItem.id as ItemID, thumbnailURL, sampleURL, fileURL, postURL, mediaType, isSnatched, isFavourite, serverId, savedFileName '
      'FROM BooruItem '
      'WHERE $postURLCondition '
      'ORDER BY BooruItem.id DESC;',
    );
    final List<BooruItem> items = [];
    if (result != null && result.isNotEmpty) {
      for (int i = 0; i < result.length; i++) {
        final currentItem = result[i];
        if (currentItem != null && currentItem.isNotEmpty) {
          final BooruItem bItem = BooruItem.fromDBRow(currentItem, []);
          items.add(bItem);
        }
      }
    }
    return items;
  }

  Future<List<BooruItem>> searchDB(
    String searchTagsString,
    String offset,
    String limit, {
    String? order,
    List<String> customConditions = const [],
    bool isDownloads = false,
  }) async {
    final db = this.db;
    if (db == null) return [];

    // --- 1. PARSE PARAMETERS ---
    // Clean input tags and separate special commands
    final List<String> rawTags = searchTagsString.trim().split(' ').where((t) => t.isNotEmpty).toList();
    final List<String> andTags = [];
    final List<String> orTags = [];
    final List<String> excludeTags = [];
    String siteQuery = '';
    bool isRandomOrder = false;
    bool isReverseOrder = false;

    for (final tag in rawTags) {
      final lowerTag = tag.toLowerCase();
      if (lowerTag.startsWith('site:') || lowerTag.startsWith('-site:')) {
        final isExclude = lowerTag.startsWith('-site:');
        final term = tag.replaceAll(RegExp('^-?site:', caseSensitive: false), '');
        siteQuery =
            "(bi.postURL ${isExclude ? 'NOT' : ''} LIKE '%$term%' OR bi.fileURL ${isExclude ? 'NOT' : ''} LIKE '%$term%') ";
      } else if (lowerTag == 'sort:random') {
        isRandomOrder = true;
      } else if (lowerTag == 'sort:reverse') {
        isReverseOrder = true;
      } else {
        // Replace booru wildcard '*' with SQLite wildcard '%'
        final String sqlTag = tag.replaceAll('*', '%');

        if (sqlTag.startsWith('-')) {
          excludeTags.add(sqlTag.substring(1));
        } else if (sqlTag.startsWith('~')) {
          orTags.add(sqlTag.substring(1));
        } else {
          andTags.add(sqlTag);
        }
      }
    }

    // --- 2. BUILD MAIN QUERY ---
    final StringBuffer sql = StringBuffer(
      'SELECT bi.id as dbid, bi.thumbnailURL, bi.sampleURL, bi.fileURL, bi.postURL, bi.mediaType, bi.isSnatched, bi.isFavourite, bi.serverId, bi.savedFileName '
      'FROM BooruItem AS bi ',
    );
    final List<String> whereClauses = [];
    final List<dynamic> args = [];

    // Only join if we need to filter by included tags
    final bool hasIncludedTags = andTags.isNotEmpty || orTags.isNotEmpty;

    if (hasIncludedTags) {
      sql.write('JOIN ImageTag AS it ON bi.id = it.booruItemID ');
      sql.write('JOIN Tag AS t ON it.tagID = t.id ');
    }

    // A. Base Filter
    whereClauses.add(isDownloads ? 'bi.isSnatched = 1' : 'bi.isFavourite = 1');

    // B. Site Filter
    if (siteQuery.isNotEmpty) whereClauses.add(siteQuery);

    // C. Custom Conditions
    if (customConditions.isNotEmpty) {
      whereClauses.add('(${customConditions.join(' AND ')})');
    }

    // D. Exclusions
    if (excludeTags.isNotEmpty) {
      final List<String> excludeConditions = [];
      for (final ex in excludeTags) {
        excludeConditions.add('t_ex.name LIKE ?');
        args.add(ex);
      }
      final excludeSql = excludeConditions.join(' OR ');

      whereClauses.add('''
        bi.id NOT IN (
          SELECT it_ex.booruItemID 
          FROM ImageTag it_ex 
          JOIN Tag t_ex ON it_ex.tagID = t_ex.id 
          WHERE $excludeSql
        )
      ''');
    }

    // E. Inclusions
    if (hasIncludedTags) {
      final List<String> allSearchTags = [...andTags, ...orTags];
      final List<String> likeConditions = [];

      for (final tag in allSearchTags) {
        likeConditions.add('t.name LIKE ?');
        args.add(tag);
      }
      whereClauses.add('(${likeConditions.join(' OR ')})');
    }

    // Apply WHERE
    if (whereClauses.isNotEmpty) {
      sql.write('WHERE ${whereClauses.join(' AND ')} ');
    }

    // --- GROUPING & INTERSECTION LOGIC (AND / OR) ---
    if (hasIncludedTags) {
      sql.write('GROUP BY bi.id ');

      final List<String> havingClauses = [];

      // MUST satisfy EVERY individual AND tag
      if (andTags.isNotEmpty) {
        for (final andTag in andTags) {
          havingClauses.add('MAX(CASE WHEN t.name LIKE ? THEN 1 ELSE 0 END) = 1');
          args.add(andTag);
        }
      }

      // MUST satisfy AT LEAST ONE of the OR tags
      if (orTags.isNotEmpty) {
        final List<String> orConditions = [];
        for (final orTag in orTags) {
          orConditions.add('t.name LIKE ?');
          args.add(orTag);
        }
        havingClauses.add('MAX(CASE WHEN ${orConditions.join(' OR ')} THEN 1 ELSE 0 END) = 1');
      }

      if (havingClauses.isNotEmpty) {
        sql.write('HAVING ${havingClauses.join(' AND ')} ');
      }
    }

    // Ordering & Pagination
    String orderByClause = 'bi.id ${order ?? (isReverseOrder ? 'ASC' : null) ?? 'DESC'}';
    if (isRandomOrder) orderByClause = 'RANDOM()';
    sql.write('ORDER BY $orderByClause LIMIT ? OFFSET ?');
    args.add(limit);
    args.add(offset);

    // --- 3. EXECUTE MAIN SEARCH ---
    final List<Map<String, dynamic>> results = await db.rawQuery(sql.toString(), args);

    if (results.isEmpty) return [];

    // --- 4. FETCH TAGS ---
    final Map<int, List<String>> tagsMap = {};
    final itemIDs = results.map((r) => r['dbid']! as int).toList();
    const int tagChunkSize = 500;
    for (int start = 0; start < itemIDs.length; start += tagChunkSize) {
      final chunk = itemIDs.sublist(start, min(start + tagChunkSize, itemIDs.length));
      final tagPlaceholders = List.filled(chunk.length, '?').join(',');
      final tagsResult = await db.rawQuery(
        'SELECT it.booruItemID, t.name '
        'FROM Tag AS t '
        'INNER JOIN ImageTag AS it ON t.id = it.tagID '
        'WHERE it.booruItemID IN ($tagPlaceholders)',
        chunk,
      );

      for (final row in tagsResult) {
        final id = row['booruItemID']! as int;
        final tagName = row['name'].toString();
        if (!tagsMap.containsKey(id)) tagsMap[id] = [];
        tagsMap[id]!.add(tagName);
      }
    }

    // --- 5. MAP RESULTS ---
    // Construct final objects using BooruItem.fromDBRow
    return results.map((row) {
      final id = row['dbid']! as int;
      final itemTags = tagsMap[id] ?? [];
      return BooruItem.fromDBRow(row, itemTags);
    }).toList();
  }

  Future<int?> resolveFlaggedStartId({
    required bool isDownloads,
    required int startIndex,
  }) async {
    final db = this.db;
    if (db == null) return null;
    final flagColumn = isDownloads ? 'isSnatched' : 'isFavourite';
    final result = await db.rawQuery(
      'SELECT id FROM BooruItem WHERE $flagColumn = 1 ORDER BY id ASC LIMIT 1 OFFSET ?',
      [max(0, startIndex)],
    );
    if (result.isEmpty) return null;
    return result.first['id'] as int?;
  }

  Future<List<BooruItem>> getFlaggedItemsAfterId({
    required bool isDownloads,
    required int lastSeenId,
    required int limit,
  }) async => (await getFlaggedBackupItemsAfterId(
    isDownloads: isDownloads,
    lastSeenId: lastSeenId,
    limit: limit,
  )).map((row) => row.item).toList();

  Future<List<({int id, BooruItem item})>> getFlaggedBackupItemsAfterId({
    required bool isDownloads,
    required int lastSeenId,
    required int limit,
  }) async {
    final db = this.db;
    if (db == null) return [];
    final flagColumn = isDownloads ? 'isSnatched' : 'isFavourite';
    final results = await db.rawQuery(
      'SELECT id as dbid, thumbnailURL, sampleURL, fileURL, postURL, mediaType, isSnatched, isFavourite '
      'FROM BooruItem '
      'WHERE $flagColumn = 1 AND id > ? '
      'ORDER BY id ASC LIMIT ?',
      [lastSeenId, limit],
    );
    if (results.isEmpty) return [];

    final itemIDs = results.map((r) => r['dbid']! as int).toList();
    final tagPlaceholders = List.filled(itemIDs.length, '?').join(',');
    final tagsResult = await db.rawQuery(
      'SELECT it.booruItemID, t.name '
      'FROM Tag AS t '
      'INNER JOIN ImageTag AS it ON t.id = it.tagID '
      'WHERE it.booruItemID IN ($tagPlaceholders)',
      itemIDs,
    );

    final Map<int, List<String>> tagsMap = {};
    for (final row in tagsResult) {
      final id = row['booruItemID']! as int;
      final tagName = row['name'].toString();
      tagsMap.putIfAbsent(id, () => []).add(tagName);
    }

    return results.map((row) {
      final id = row['dbid']! as int;
      return (id: id, item: BooruItem.fromDBRow(row, tagsMap[id] ?? []));
    }).toList();
  }

  Future<List<Tag>> getAllTags() async {
    final List? result = await db?.rawQuery('SELECT name, tagType, updatedAt FROM Tag');
    final List<Tag> tags = [];
    if (result != null && result.isNotEmpty) {
      for (int i = 0; i < result.length; i++) {
        final currentItem = result[i];
        if (currentItem != null && currentItem.isNotEmpty) {
          tags.add(Tag.fromJson(currentItem));
        }
      }
    }
    return tags;
  }

  Future<int> searchDBCount(
    String searchTagsString, {
    List<String> customConditions = const [],
    bool isDownloads = false,
  }) async {
    final db = this.db;
    if (db == null) return 0;

    // --- 1. PARSE PARAMETERS ---
    final List<String> rawTags = searchTagsString.trim().split(' ').where((t) => t.isNotEmpty).toList();
    final List<String> andTags = [];
    final List<String> orTags = [];
    final List<String> excludeTags = [];
    String siteQuery = '';

    for (final tag in rawTags) {
      final lowerTag = tag.toLowerCase();

      if (lowerTag.startsWith('site:') || lowerTag.startsWith('-site:')) {
        final isExclude = lowerTag.startsWith('-site:');
        final term = tag.replaceAll(RegExp('^-?site:', caseSensitive: false), '');
        siteQuery =
            "(bi.postURL ${isExclude ? 'NOT' : ''} LIKE '%$term%' OR bi.fileURL ${isExclude ? 'NOT' : ''} LIKE '%$term%')";
      } else if (lowerTag == 'sort:random' || lowerTag == 'sort:reverse') {
        // do nothing
      } else {
        // Replace booru wildcard '*' with SQLite wildcard '%'
        final String sqlTag = tag.replaceAll('*', '%');

        if (sqlTag.startsWith('-')) {
          excludeTags.add(sqlTag.substring(1));
        } else if (sqlTag.startsWith('~')) {
          orTags.add(sqlTag.substring(1));
        } else {
          andTags.add(sqlTag);
        }
      }
    }

    // --- 2. BUILD COUNT QUERY ---
    final StringBuffer sql = StringBuffer('SELECT COUNT(*) as count FROM BooruItem AS bi ');
    final List<String> whereClauses = [];
    final List<dynamic> args = [];

    // Join tables ONLY if filtering by included tags
    final bool hasIncludedTags = andTags.isNotEmpty || orTags.isNotEmpty;

    if (hasIncludedTags) {
      sql.write('JOIN ImageTag AS it ON bi.id = it.booruItemID ');
      sql.write('JOIN Tag AS t ON it.tagID = t.id ');
    }

    // --- 3. APPLY FILTERS ---

    // A. Base Filter
    whereClauses.add(isDownloads ? 'bi.isSnatched = 1' : 'bi.isFavourite = 1');

    // B. Site Filter
    if (siteQuery.isNotEmpty) whereClauses.add(siteQuery);

    // C. Custom Conditions
    if (customConditions.isNotEmpty) {
      whereClauses.add('(${customConditions.join(' AND ')})');
    }

    // D. Exclusions
    if (excludeTags.isNotEmpty) {
      final List<String> excludeConditions = [];
      for (final ex in excludeTags) {
        excludeConditions.add('t_ex.name LIKE ?');
        args.add(ex);
      }
      final excludeSql = excludeConditions.join(' OR ');

      whereClauses.add('''
        bi.id NOT IN (
          SELECT it_ex.booruItemID 
          FROM ImageTag it_ex 
          JOIN Tag t_ex ON it_ex.tagID = t_ex.id 
          WHERE $excludeSql
        )
      ''');
    }

    // E. Inclusions
    if (hasIncludedTags) {
      final List<String> allSearchTags = [...andTags, ...orTags];
      final List<String> likeConditions = [];

      for (final tag in allSearchTags) {
        likeConditions.add('t.name LIKE ?');
        args.add(tag);
      }
      whereClauses.add('(${likeConditions.join(' OR ')})');
    }

    // Apply WHERE
    if (whereClauses.isNotEmpty) {
      sql.write('WHERE ${whereClauses.join(' AND ')} ');
    }

    // --- 4. INTERSECTION LOGIC ---
    if (hasIncludedTags) {
      sql.write('GROUP BY bi.id ');

      final List<String> havingClauses = [];

      // MUST satisfy EVERY individual AND tag
      if (andTags.isNotEmpty) {
        for (final andTag in andTags) {
          havingClauses.add('MAX(CASE WHEN t.name LIKE ? THEN 1 ELSE 0 END) = 1');
          args.add(andTag);
        }
      }

      // MUST satisfy AT LEAST ONE of the OR tags
      if (orTags.isNotEmpty) {
        final List<String> orConditions = [];
        for (final orTag in orTags) {
          orConditions.add('t.name LIKE ?');
          args.add(orTag);
        }
        havingClauses.add('MAX(CASE WHEN ${orConditions.join(' OR ')} THEN 1 ELSE 0 END) = 1');
      }

      if (havingClauses.isNotEmpty) {
        sql.write('HAVING ${havingClauses.join(' AND ')} ');
      }

      final fullSql = 'SELECT COUNT(*) as total FROM ($sql)';
      final result = await db.rawQuery(fullSql, args);
      return result.first['total'] as int? ?? 0;
    } else {
      final result = await db.rawQuery(sql.toString(), args);
      return result.first['count'] as int? ?? 0;
    }
  }

  Future<int> getFavouritesCount() async {
    List? result;
    result = await db?.rawQuery('SELECT COUNT(*) as count FROM BooruItem WHERE isFavourite = 1');

    if (result != null) {
      return result.first['count'];
    } else {
      return 0;
    }
  }

  Future<int> getSnatchedCount() async {
    List? result;
    result = await db?.rawQuery('SELECT COUNT(*) as count FROM BooruItem WHERE isSnatched = 1');

    if (result != null) {
      return result.first['count'];
    } else {
      return 0;
    }
  }

  Future<void> clearSnatched() async {
    await db?.rawUpdate('UPDATE BooruItem SET isSnatched = 0');
    unawaited(deleteUntracked());
  }

  Future<void> clearFavourites() async {
    await db?.rawUpdate('UPDATE BooruItem SET isFavourite = 0');
    unawaited(deleteUntracked());
  }

  /// Adds tags for a BooruItem to the database
  Future<void> updateTags(List<String> tags, String? itemID) async {
    if (itemID == null) {
      return;
    }
    String? id = '';
    // TODO rewrite using batch
    for (final tag in tags) {
      id = await getTagID(tag);
      if (id.isEmpty) {
        final result = await db?.rawInsert('INSERT INTO Tag(name) VALUES(?)', [tag]);
        id = result?.toString();
      }
      await db?.rawInsert('INSERT INTO ImageTag(tagID, booruItemID) VALUES(?,?)', [id, itemID]);
    }
  }

  /// Adds tags for a BooruItem to the database
  Future<void> updateTagsFromObjects(List<Tag> tags) async {
    String? id = '';
    // TODO rewrite using batch
    for (final tag in tags) {
      id = await getTagID(tag.fullString);
      if (id.isEmpty) {
        final result = await db?.rawInsert('INSERT INTO Tag(name, tagType, updatedAt) VALUES(?,?,?)', [
          tag.fullString,
          tag.tagType.name,
          tag.updatedAt,
        ]);
        id = result?.toString();
      } else {
        await db?.rawUpdate('UPDATE Tag SET tagType = ?,updatedAt = ? WHERE id = ?', [
          tag.tagType.name,
          tag.updatedAt,
          id,
        ]);
      }
    }
    return;
  }

  /// Gets a tag id from the database
  Future<String> getTagID(String tagName) async {
    // TODO rewrite using batch
    final result = await db?.rawQuery('SELECT id FROM Tag WHERE name IN (?)', [tagName]);
    if (result != null && result.isNotEmpty) {
      return result.first['id'].toString();
    } else {
      return '';
    }
  }

  /// Get a list of tags from the database based on an input
  Future<List<String>> getTags(String queryStr, int limit) async {
    final List<String> tags = [];
    final result = await db?.rawQuery('SELECT DISTINCT name FROM Tag WHERE lower(name) LIKE (?) LIMIT $limit', [
      '${queryStr.toLowerCase()}%',
    ]);
    if (result != null && result.isNotEmpty) {
      for (int i = 0; i < result.length; i++) {
        tags.add(result[i]['name'].toString());
      }
    }
    return tags;
  }

  /// Get tags sorted by usage count (how many items they're attached to)
  /// If [queryStr] is provided, filters tags that start with the query
  /// Returns a list of maps with 'name' and 'count' keys
  Future<List<({String name, int count})>> getTagsByUsageCount(String? queryStr, int limit) async {
    final List<({String name, int count})> tags = [];

    String query;
    List<Object?> args;

    if (queryStr != null && queryStr.isNotEmpty) {
      query = '''
        SELECT t.name, COUNT(it.booruItemID) as count
        FROM Tag t
        LEFT JOIN ImageTag it ON t.id = it.tagID
        WHERE lower(t.name) LIKE (?)
        GROUP BY t.id
        ORDER BY count DESC
        LIMIT ?
      ''';
      args = ['${queryStr.toLowerCase()}%', limit];
    } else {
      query = '''
        SELECT t.name, COUNT(it.booruItemID) as count
        FROM Tag t
        LEFT JOIN ImageTag it ON t.id = it.tagID
        GROUP BY t.id
        ORDER BY count DESC
        LIMIT ?
      ''';
      args = [limit];
    }

    final result = await db?.rawQuery(query, args);
    if (result != null && result.isNotEmpty) {
      for (final row in result) {
        final name = row['name']?.toString() ?? '';
        final count = row['count'] as int? ?? 0;
        if (name.isNotEmpty) {
          tags.add((name: name, count: count));
        }
      }
    }
    return tags;
  }

  /// functions related to tab backup logic:
  Future<void> addTabRestore(String restore) async {
    final result = await db?.rawQuery('SELECT id FROM TabRestore ORDER BY id DESC LIMIT 1');
    if (result != null && result.isNotEmpty) {
      // replace existing entry
      await db?.rawUpdate('UPDATE TabRestore SET restore = ? WHERE id = ?;', [restore, result[0]['id'].toString()]);
    } else {
      // or add new if no entries
      await db?.rawInsert('INSERT INTO TabRestore(restore) VALUES(?);', [restore]);
    }

    // clear all then add a new one
    // await clearTabRestore();
    // await db?.rawInsert("INSERT INTO TabRestore(restore) VALUES(?);", [restore]);
    return;
  }

  Future<void> clearTabRestore() async {
    await db?.rawDelete('DELETE FROM TabRestore WHERE id IS NOT NULL;'); // remove previous items
    return;
  }

  Future<String?> getTabRestore() async {
    final result = await db?.rawQuery('SELECT id, restore FROM TabRestore ORDER BY id DESC LIMIT 1;');
    String? restoreItem;
    if (result != null && result.isNotEmpty) {
      restoreItem = result[0]['restore'].toString();
    }
    return restoreItem;
  }

  Future<void> removeTabRestore(String id) async {
    await db?.rawDelete('DELETE FROM TabRestore WHERE id=?;', [id]);
    return;
  }
  ///////

  /// Remove duplicates and add every new search to history table
  Future<void> updateSearchHistory(String searchText, String? booruType, String? booruName) async {
    // trim extra spaces
    searchText = searchText.trim();

    // remove non-favourite duplicates of new entry
    const String notFavouriteQuery = "(isFavourite != '1' OR isFavourite is null)";
    await db?.rawDelete(
      'DELETE FROM SearchHistory WHERE searchText=? AND booruType=? AND booruName=? AND $notFavouriteQuery;',
      [searchText, booruType, booruName],
    );

    final favouriteDuplicates = await db?.rawQuery(
      "SELECT * FROM SearchHistory WHERE searchText=? AND booruType=? AND booruName=? AND isFavourite == '1';",
      [searchText, booruType, booruName],
    );
    if (favouriteDuplicates == null || favouriteDuplicates.isEmpty) {
      // insert new entry only if it wasn't favourited before
      await db?.rawInsert('INSERT INTO SearchHistory(searchText, booruType, booruName) VALUES(?,?,?)', [
        searchText,
        booruType,
        booruName,
      ]);
    } else {
      // otherwise update the last seartch time
      await db?.rawUpdate(
        "UPDATE SearchHistory SET timestamp = CURRENT_TIMESTAMP WHERE searchText=? AND booruType=? AND booruName=? AND isFavourite == '1';",
        [searchText, booruType, booruName],
      );
    }

    // remove everything except last X entries (ignores favourited)
    await db?.rawDelete(
      'DELETE FROM SearchHistory WHERE $notFavouriteQuery AND id NOT IN (SELECT id FROM SearchHistory WHERE $notFavouriteQuery ORDER BY id DESC LIMIT ${Constants.historyLimit});',
    );
  }

  /// Get search history entries
  Future<List<HistoryItem>> getSearchHistory() async {
    final metaData = await db?.rawQuery('SELECT * FROM SearchHistory GROUP BY searchText, booruName ORDER BY id DESC');
    final List<Map<String, dynamic>> result = [];
    metaData?.forEach((s) {
      result.add({
        'id': s['id'],
        'searchText': s['searchText'].toString(),
        'booruType': s['booruType'].toString(),
        'booruName': s['booruName'].toString(),
        'isFavourite': s['isFavourite'].toString(),
        'timestamp': s['timestamp'].toString(),
      });
    });
    return List.from(result.map(HistoryItem.fromMap));
  }

  Future<List<Map<String, dynamic>>> exportSearchHistoryRows() async {
    final result = await db?.rawQuery(
      'SELECT id, booruType, booruName, searchText, isFavourite, timestamp FROM SearchHistory ORDER BY id ASC',
    );
    return result ?? [];
  }

  Future<void> importSearchHistoryRows(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final batch = db?.batch();
    for (final row in rows) {
      final searchText = row['searchText']?.toString().trim();
      if (searchText == null || searchText.isEmpty) continue;
      final booruType = row['booruType']?.toString();
      final booruName = row['booruName']?.toString();
      batch?.rawDelete(
        'DELETE FROM SearchHistory WHERE searchText = ? AND booruType IS ? AND booruName IS ?',
        [searchText, booruType, booruName],
      );
      batch?.rawInsert(
        'INSERT INTO SearchHistory(booruType, booruName, searchText, isFavourite, timestamp) VALUES(?, ?, ?, ?, ?)',
        [
          booruType,
          booruName,
          searchText,
          _intFromBackupValue(row['isFavourite']),
          row['timestamp']?.toString(),
        ],
      );
    }
    await batch?.commit(noResult: true);
    const String notFavouriteQuery = "(isFavourite != '1' OR isFavourite is null)";
    await db?.rawDelete(
      'DELETE FROM SearchHistory WHERE $notFavouriteQuery AND id NOT IN (SELECT id FROM SearchHistory WHERE $notFavouriteQuery ORDER BY id DESC LIMIT ${Constants.historyLimit});',
    );
  }

  Future<List<HistoryItem>> getLatestSearchHistory() async {
    final metaData = await db?.rawQuery(
      'SELECT * FROM (SELECT * FROM SearchHistory ORDER BY timestamp DESC LIMIT 20)',
    );
    final List<Map<String, dynamic>> result = [];
    metaData?.forEach((s) {
      result.add({
        'id': s['id'],
        'searchText': s['searchText'].toString(),
        'booruType': s['booruType'].toString(),
        'booruName': s['booruName'].toString(),
        'isFavourite': s['isFavourite'].toString(),
        'timestamp': s['timestamp'].toString(),
      });
    });
    return List.from(result.map(HistoryItem.fromMap));
  }

  Future<List<String>> getSearchHistoryByInput(String queryStr, int limit) async {
    final List<String> tags = [];
    final result = await db?.rawQuery(
      'SELECT DISTINCT searchText FROM SearchHistory WHERE lower(searchText) LIKE (?) LIMIT $limit',
      ['${queryStr.toLowerCase()}%'],
    );
    if (result != null && result.isNotEmpty) {
      for (int i = 0; i < result.length; i++) {
        tags.add(result[i]['searchText'].toString());
      }
    }
    return tags;
  }

  /// Delete entry from search history (if no id given - clears everything)
  Future<void> deleteFromSearchHistory(int? id) async {
    if (id != null) {
      await db?.rawDelete('DELETE FROM SearchHistory WHERE id IN (?)', [id]);
    } else {
      await db?.rawDelete('DELETE FROM SearchHistory WHERE id IS NOT NULL');
    }
    return;
  }

  /// Set/unset search history entry as favourite
  Future<void> setFavouriteSearchHistory(int id, bool isFavourite) async {
    await db?.rawUpdate('UPDATE SearchHistory SET isFavourite = ? WHERE id = ?', [Tools.boolToInt(isFavourite), id]);
    return;
  }

  ///////
  /// Pinned Tags methods

  /// Add a pinned tag (global or booru-specific)
  Future<int?> addPinnedTag(
    String tagName, {
    String? booruType,
    String? booruName,
    List<String> labels = const [],
  }) async {
    // Check if already pinned with same scope
    final existing = await db?.rawQuery(
      'SELECT id FROM PinnedTag WHERE tagName = ? AND (booruName IS ? OR (booruName = ? AND booruType = ?))',
      [tagName, booruName, booruName, booruType],
    );
    if (existing != null && existing.isNotEmpty) {
      return null; // Already pinned
    }

    final pinnedAt = DateTime.now().millisecondsSinceEpoch;
    final labelsString = labels.isNotEmpty ? labels.join(',') : null;
    final result = await db?.rawInsert(
      'INSERT INTO PinnedTag(tagName, booruType, booruName, pinnedAt, sortOrder, label) VALUES(?, ?, ?, ?, ?, ?)',
      [tagName, booruType, booruName, pinnedAt, 0, labelsString],
    );
    return result;
  }

  /// Remove a pinned tag by id
  Future<void> removePinnedTag(int id) async {
    await db?.rawDelete('DELETE FROM PinnedTag WHERE id = ?', [id]);
  }

  /// Remove a pinned tag by tagName and scope
  Future<void> removePinnedTagByName(String tagName, {String? booruType, String? booruName}) async {
    if (booruName == null) {
      await db?.rawDelete('DELETE FROM PinnedTag WHERE tagName = ? AND booruName IS NULL', [tagName]);
    } else {
      await db?.rawDelete(
        'DELETE FROM PinnedTag WHERE tagName = ? AND booruName = ? AND booruType = ?',
        [tagName, booruName, booruType],
      );
    }
  }

  /// Get all pinned tags (both global and booru-specific for the given booru)
  Future<List<PinnedTag>> getPinnedTags({String? booruType, String? booruName}) async {
    final List<Map<String, dynamic>>? result = await db?.rawQuery(
      'SELECT * FROM PinnedTag WHERE booruName IS NULL OR (booruName = ? AND booruType = ?) ORDER BY sortOrder ASC, pinnedAt DESC',
      [booruName, booruType],
    );

    if (result == null || result.isEmpty) {
      return [];
    }

    return result.map(PinnedTag.fromMap).toList();
  }

  /// Get all pinned tags (regardless of booru)
  Future<List<PinnedTag>> getAllPinnedTags() async {
    final List<Map<String, dynamic>>? result = await db?.rawQuery(
      'SELECT * FROM PinnedTag ORDER BY sortOrder ASC, pinnedAt DESC',
    );

    if (result == null || result.isEmpty) {
      return [];
    }

    return result.map(PinnedTag.fromMap).toList();
  }

  Future<List<Map<String, dynamic>>> exportPinnedTagRows() async {
    final result = await db?.rawQuery(
      'SELECT id, tagName, booruType, booruName, pinnedAt, sortOrder, label FROM PinnedTag ORDER BY sortOrder ASC, pinnedAt DESC',
    );
    return result ?? [];
  }

  Future<void> importPinnedTagRows(List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return;
    final batch = db?.batch();
    for (final row in rows) {
      final tagName = row['tagName']?.toString().trim();
      if (tagName == null || tagName.isEmpty) continue;
      final booruType = row['booruType']?.toString();
      final booruName = row['booruName']?.toString();
      batch?.rawDelete(
        'DELETE FROM PinnedTag WHERE tagName = ? AND booruName IS ? AND booruType IS ?',
        [tagName, booruName, booruType],
      );
      batch?.rawInsert(
        'INSERT INTO PinnedTag(tagName, booruType, booruName, pinnedAt, sortOrder, label) VALUES(?, ?, ?, ?, ?, ?)',
        [
          tagName,
          booruType,
          booruName,
          _intFromBackupValue(row['pinnedAt']) ?? DateTime.now().millisecondsSinceEpoch,
          _intFromBackupValue(row['sortOrder']) ?? 0,
          row['label']?.toString(),
        ],
      );
    }
    await batch?.commit(noResult: true);
  }

  int? _intFromBackupValue(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  /// Check if a tag is pinned (either globally or for specific booru)
  Future<PinnedTag?> getPinnedTag(String tagName, {String? booruType, String? booruName}) async {
    // First check for booru-specific pin
    if (booruName != null) {
      final booruSpecific = await db?.rawQuery(
        'SELECT * FROM PinnedTag WHERE tagName = ? AND booruName = ? AND booruType = ?',
        [tagName, booruName, booruType],
      );
      if (booruSpecific != null && booruSpecific.isNotEmpty) {
        return PinnedTag.fromMap(booruSpecific.first);
      }
    }

    // Then check for global pin
    final global = await db?.rawQuery(
      'SELECT * FROM PinnedTag WHERE tagName = ? AND booruName IS NULL',
      [tagName],
    );
    if (global != null && global.isNotEmpty) {
      return PinnedTag.fromMap(global.first);
    }

    return null;
  }

  /// Update sort order for pinned tags
  Future<void> updatePinnedTagOrder(int id, int sortOrder) async {
    await db?.rawUpdate('UPDATE PinnedTag SET sortOrder = ? WHERE id = ?', [sortOrder, id]);
  }

  /// Batch update sort order for multiple pinned tags
  Future<void> updatePinnedTagsOrder(List<PinnedTag> tags) async {
    final batch = db?.batch();
    for (int i = 0; i < tags.length; i++) {
      batch?.rawUpdate('UPDATE PinnedTag SET sortOrder = ? WHERE id = ?', [i, tags[i].id]);
    }
    await batch?.commit(noResult: true);
  }

  /// Update labels for a pinned tag (stored as comma-separated string)
  Future<void> updatePinnedTagLabels(int id, List<String> labels) async {
    final labelsString = labels.join(',');
    await db?.rawUpdate('UPDATE PinnedTag SET label = ? WHERE id = ?', [labelsString, id]);
  }

  /// Get all unique labels from pinned tags (parses comma-separated labels)
  Future<List<String>> getPinnedTagLabels({String? booruType, String? booruName}) async {
    final List<Map<String, dynamic>>? result = await db?.rawQuery(
      "SELECT DISTINCT label FROM PinnedTag WHERE label IS NOT NULL AND label != '' AND (booruName IS NULL OR (booruName = ? AND booruType = ?))",
      [booruName, booruType],
    );

    if (result == null || result.isEmpty) {
      return [];
    }

    // Parse comma-separated labels and collect unique ones
    final Set<String> uniqueLabels = {};
    for (final row in result) {
      final labelString = row['label'] as String;
      final labels = labelString.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty);
      uniqueLabels.addAll(labels);
    }

    final labelsList = uniqueLabels.toList()..sort();
    return labelsList;
  }

  /// Return a list of boolean for isSnatched and isFavourite
  Future<List<bool>> getTrackedValues(BooruItem item) async {
    final List<bool> values = [false, false];
    List? result;

    // DateTime startTime = DateTime.now();
    if (BooruItem.isHydrusPost(item.postURL)) {
      final rows = await getMultipleTrackedValues([item]);
      return rows.firstOrNull ?? values;
    }
    if (item.fileURL.contains('sankakucomplex.com') ||
        item.fileURL.contains('rule34.xxx') ||
        item.fileURL.contains('paheal.net')) {
      // compare by post url, not file url (for example: r34xxx changes urls based on country)
      result = await db?.rawQuery(
        'SELECT postURL, isFavourite, isSnatched, savedFileName FROM BooruItem WHERE postURL = ?',
        [item.postURL],
      );
    } else {
      result = await db?.rawQuery(
        'SELECT postURL, isFavourite, isSnatched, savedFileName FROM BooruItem WHERE fileURL = ?',
        [item.fileURL],
      );
    }
    // print("getTrackedValues: ${DateTime.now().difference(startTime).inMilliseconds}ms"); // performance test
    if (result != null && result.isNotEmpty) {
      values[0] = Tools.intToBool(result.first['isSnatched']);
      values[1] = Tools.intToBool(result.first['isFavourite']);
      if (result.first['postURL'] == item.postURL) _restoreSavedFileName(item, result.first['savedFileName']);
    }
    return values;
  }

  /// Match flags by canonical post identity in bounded pages.
  Future<List<List<bool>>> getMultipleTrackedValues(List<BooruItem> items) async {
    final database = db;
    if (database == null || items.isEmpty) return [];
    final urls = items.map((item) => BooruItem.postIdentity(item.postURL)).toSet().toList();
    final tracked = <String, Map<String, Object?>>{};
    const chunkSize = 250;
    for (var start = 0; start < urls.length; start += chunkSize) {
      final keys = urls.skip(start).take(chunkSize).toList();
      final placeholders = List.filled(keys.length, '?').join(',');
      final rows = await database.rawQuery(
        'SELECT postURL, isFavourite, isSnatched, savedFileName FROM BooruItem WHERE ${_postColumn(keys)} IN ($placeholders)',
        keys,
      );
      for (final row in rows) {
        tracked.putIfAbsent(BooruItem.postIdentity(row['postURL']! as String), () => row);
      }
    }
    return items.map((item) {
      final row = tracked[BooruItem.postIdentity(item.postURL)];
      _restoreSavedFileName(item, row?['savedFileName']);
      return [Tools.intToBool(row?['isSnatched'] as int? ?? 0), Tools.intToBool(row?['isFavourite'] as int? ?? 0)];
    }).toList();
  }

  void _restoreSavedFileName(BooruItem item, dynamic value) {
    if (value is String && value.isNotEmpty && value != 'null') item.savedFileName = value;
  }

  /// Deletes booruItems which are no longer favourited or snatched
  Future<bool> deleteUntracked() async {
    final result = await db?.rawQuery(
      'SELECT id FROM BooruItem WHERE (isFavourite = 0 OR isFavourite IS NULL) AND (isSnatched = 0 OR isSnatched IS NULL)',
    );
    if (result != null && result.isNotEmpty) {
      await deleteItem(result.map((r) => r['id'].toString()).toList());
    }
    return true;
  }

  /// Deletes a BooruItem and its tags from the database
  Future<void> deleteItem(List<String> itemIDs) async {
    Logger.Inst().log(
      'DBHandler deleting ${itemIDs.length} items',
      'DBHandler',
      'deleteItem',
      LogTypes.booruHandlerInfo,
    );
    const int chunkSize = 1000;
    for (int i = 0; i < (itemIDs.length / chunkSize).ceil(); i++) {
      final chunk = itemIDs.sublist(i * chunkSize, min(itemIDs.length, (i + 1) * chunkSize));
      final batch = db?.batch();
      for (final id in chunk) {
        batch?.rawDelete('DELETE FROM BooruItem WHERE id = ?', [id]);
        batch?.rawDelete('DELETE FROM ImageTag WHERE booruItemID = ?', [id]);
      }
      await batch?.commit(noResult: true);
    }
  }

  //

  Future<void> fixBooruItems(ValueChanged<String>? onStatusUpdate) async {
    try {
      await convertGelbooruServers(
        'img4',
        'img4',
        onStatusUpdate,
      ); // latest change i4->2, v3->4, ~early-mid December 25
      await fixR34XXXPostUrls(onStatusUpdate);
      await fixSankakuPostUrls(onStatusUpdate);
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        s: s,
        'DBHandler',
        'fixBooruItems',
        LogTypes.exception,
      );
    }
  }

  Future<void> convertGelbooruServers(
    String newImgServer,
    String newVidServer,
    ValueChanged<String>? onStatusUpdate,
  ) async {
    // TODO 15.06.2026 they have both images and videos on img4 now, probably will have to update logic to differentiate between them through file extension if they divide them again in the future. Maybe add some kind of remote config on github to update this logic without needing to update the app?
    final List<String> conditions = [];
    for (final server in [
      {'img': newImgServer},
      {'video-cdn': newVidServer},
    ]) {
      for (final type in ['fileURL', 'sampleURL', 'thumbnailURL']) {
        conditions.add(
          "($type LIKE '%${server.keys.first}%.gelbooru.com%' AND $type NOT LIKE '%${server.values.first}.gelbooru.com%')",
        );
      }
    }

    // gelbooru moves images (imgN) and videos (cdnN) to new servers from time to time?
    final List<Map<String, dynamic>> items =
        await db?.rawQuery(
          'SELECT id, fileURL, sampleURL, thumbnailURL FROM BooruItem WHERE '
          "(${conditions.join(' OR ')} " // migrate to other servers
          "OR fileURL LIKE 'https://%//%' OR sampleURL LIKE 'https://%//%' OR thumbnailURL LIKE 'https://%//%') " // fix multiple slashes (except https://)
          "AND postURL LIKE '%gelbooru.com%';",
        ) ??
        [];

    const int chunkSize = 1000;
    for (int i = 0; i < (items.length / chunkSize).ceil(); i++) {
      final batch = db?.batch();
      final chunk = items.sublist(i * chunkSize, min(items.length, (i + 1) * chunkSize));
      onStatusUpdate?.call('Gelbooru: ${i * chunkSize}/${items.length}');
      for (final Map<String, dynamic> item in chunk) {
        final String newFileURL = item['fileURL']
            .toString()
            .replaceAllMapped(RegExp(r'img(\d+).gelbooru.com'), (m) => '$newImgServer.gelbooru.com')
            .replaceAllMapped(RegExp(r'video-cdn(\d+).gelbooru.com'), (m) => '$newVidServer.gelbooru.com')
            .replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/');
        final String newSampleURL = item['sampleURL']
            .toString()
            .replaceAllMapped(RegExp(r'img(\d+).gelbooru.com'), (m) => '$newImgServer.gelbooru.com')
            .replaceAllMapped(RegExp(r'video-cdn(\d+).gelbooru.com'), (m) => '$newVidServer.gelbooru.com')
            .replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/');
        final String newThumbnailURL = item['thumbnailURL']
            .toString()
            .replaceAllMapped(RegExp(r'img(\d+).gelbooru.com'), (m) => '$newImgServer.gelbooru.com')
            .replaceAllMapped(RegExp(r'video-cdn(\d+).gelbooru.com'), (m) => '$newVidServer.gelbooru.com')
            .replaceFirstMapped(RegExp('(?<!https?:)//'), (m) => '/');
        batch?.rawUpdate(
          'UPDATE BooruItem SET fileURL = ?, sampleURL = ?, thumbnailURL = ? WHERE id = ?;',
          [newFileURL, newSampleURL, newThumbnailURL, item['id']],
        );
      }
      await batch?.commit(noResult: true);
    }
  }

  Future<void> fixR34XXXPostUrls(ValueChanged<String>? onStatusUpdate) async {
    // 2.4.4+4203 introduced a bug where postURL was changed to api.rule34.xxx, this fixes those entries back to just rule34.xxx

    final List<Map<String, dynamic>> items =
        await db?.rawQuery(
          "SELECT id, postURL FROM BooruItem WHERE postURL LIKE '%api.rule34.xxx%';",
        ) ??
        [];

    const int chunkSize = 1000;
    for (int i = 0; i < (items.length / chunkSize).ceil(); i++) {
      final batch = db?.batch();
      final chunk = items.sublist(i * chunkSize, min(items.length, (i + 1) * chunkSize));
      onStatusUpdate?.call('R34XXX: ${i * chunkSize}/${items.length}');
      for (final Map<String, dynamic> item in chunk) {
        final String newPostURL = item['postURL'].toString().replaceAll('api.rule34.xxx', 'rule34.xxx');
        batch?.rawUpdate(
          'UPDATE BooruItem SET postURL = ? WHERE id = ?;',
          [newPostURL, item['id']],
        );
      }
      await batch?.commit(noResult: true);
    }
  }

  Future<void> fixSankakuPostUrls(ValueChanged<String>? onStatusUpdate) async {
    // update Sankaku post URLs from chan.sankakucomplex.com/post/show/$id to sankaku.app/posts/$id

    final List<Map<String, dynamic>> items =
        await db?.rawQuery(
          "SELECT id, postURL FROM BooruItem WHERE postURL LIKE 'https://chan.sankakucomplex.com/post/show/%';",
        ) ??
        [];

    const int chunkSize = 1000;
    for (int i = 0; i < (items.length / chunkSize).ceil(); i++) {
      final batch = db?.batch();
      final chunk = items.sublist(i * chunkSize, min(items.length, (i + 1) * chunkSize));
      onStatusUpdate?.call('Sankaku: ${i * chunkSize}/${items.length}');
      for (final Map<String, dynamic> item in chunk) {
        final String newPostURL = item['postURL'].toString().replaceAll(
          'https://chan.sankakucomplex.com/post/show/',
          'https://sankaku.app/posts/',
        );
        batch?.rawUpdate(
          'UPDATE BooruItem SET postURL = ? WHERE id = ?;',
          [newPostURL, item['id']],
        );
      }
      await batch?.commit(noResult: true);
    }
  }

  /// Scans for empty tags and direct duplicates, then deletes them.
  Future<void> tagsCleanup() async {
    if (db == null) return;

    try {
      final emptyTags = await db?.rawQuery("SELECT id FROM Tag WHERE trim(name) = '' OR name IS NULL") ?? [];

      if (emptyTags.isNotEmpty) {
        Logger.Inst().log(
          '[TagCleanup] Found ${emptyTags.length} empty tags. Removing...',
          'DBHandler',
          'tagsCleanup',
          LogTypes.booruHandlerInfo,
        );

        await db?.transaction((txn) async {
          final ids = emptyTags.map((e) => e['id']! as int).toList();
          final placeholders = List.filled(ids.length, '?').join(',');
          await txn.rawDelete('DELETE FROM ImageTag WHERE tagID IN ($placeholders)', ids);
          await txn.rawDelete('DELETE FROM Tag WHERE id IN ($placeholders)', ids);
        });
      }

      //

      final duplicateGroups =
          await db?.rawQuery('''
        SELECT name as cleanName, COUNT(*) as count 
        FROM Tag 
        GROUP BY name 
        HAVING count > 1
      ''') ??
          [];

      if (duplicateGroups.isEmpty) return;

      Logger.Inst().log(
        '[TagCleanup] Found ${duplicateGroups.length} duplicate tag groups.',
        'DBHandler',
        'tagsCleanup',
        LogTypes.booruHandlerInfo,
      );

      for (final g in duplicateGroups) {
        final String cleanName = g['cleanName'].toString();

        final variants =
            await db?.rawQuery('SELECT id, name FROM Tag WHERE name = ? ORDER BY id ASC', [cleanName]) ?? [];

        if (variants.length < 2) continue;

        int winnerId = -1;
        int maxUsage = -1;

        for (final v in variants) {
          final int id = v['id']! as int;
          final int count =
              Sqflite.firstIntValue(await db?.rawQuery('SELECT COUNT(*) FROM ImageTag WHERE tagID = ?', [id]) ?? []) ??
              0;

          if (count > maxUsage) {
            maxUsage = count;
            winnerId = id;
          }
        }

        await db?.transaction((txn) async {
          for (final v in variants) {
            final int id = v['id']! as int;
            if (id == winnerId) continue;
            await txn.rawUpdate(
              '''
              UPDATE ImageTag 
              SET tagID = ? 
              WHERE tagID = ? 
              AND booruItemID NOT IN (
                SELECT booruItemID FROM ImageTag WHERE tagID = ?
              )
            ''',
              [winnerId, id, winnerId],
            );
            await txn.rawDelete('DELETE FROM ImageTag WHERE tagID = ?', [id]);
            await txn.rawDelete('DELETE FROM Tag WHERE id = ?', [id]);
          }
        });
        if (kDebugMode) {
          Logger.Inst().log(
            '[TagCleanup] Removed duplicate tags for "$cleanName".',
            'DBHandler',
            'tagsCleanup',
            LogTypes.booruHandlerInfo,
          );
        }
      }

      Logger.Inst().log(
        '[TagCleanup] Done.',
        'DBHandler',
        'tagsCleanup',
        LogTypes.booruHandlerInfo,
      );
    } catch (e, s) {
      Logger.Inst().log(
        e.toString(),
        s: s,
        'DBHandler',
        'deduplicateTags',
        LogTypes.exception,
      );
    }
  }
}
