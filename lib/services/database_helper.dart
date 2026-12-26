import 'dart:convert';

import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:my_blood_pressure/models/blood_pressure_record.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;

  DatabaseHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB('blood_pressure.db');
    return _database!;
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, filePath);

    return await openDatabase(path,
        version: 2, onCreate: _createDB, onUpgrade: _upgradeDB);
  }

  Future<void> _createDB(Database db, int version) async {
    // 2.1 血压记录表
    await db.execute('''
      CREATE TABLE blood_pressure_record (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        systolic INTEGER NOT NULL,
        diastolic INTEGER NOT NULL,
        heart_rate INTEGER,
        measure_time_ms INTEGER NOT NULL,
        note TEXT,
        temperature REAL,
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL
      )
    ''');

    // Index for measure_time_ms
    await db.execute(
      'CREATE INDEX idx_bpr_measure_time_ms ON blood_pressure_record(measure_time_ms)',
    );

    // 2.2 标签表
    await db.execute('''
      CREATE TABLE tag (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        color INTEGER,
        created_at_ms INTEGER NOT NULL
      )
    ''');

    // 2.3 记录-标签关联表
    await db.execute('''
      CREATE TABLE record_tag (
        record_id INTEGER NOT NULL,
        tag_id INTEGER NOT NULL,
        PRIMARY KEY (record_id, tag_id),
        FOREIGN KEY (record_id) REFERENCES blood_pressure_record (id) ON DELETE CASCADE,
        FOREIGN KEY (tag_id) REFERENCES tag (id) ON DELETE CASCADE
      )
    ''');

    // Index for tag_id
    await db.execute(
      'CREATE INDEX idx_record_tag_tag_id ON record_tag(tag_id)',
    );

    // 2.4 应用设置表
    await db.execute('''
      CREATE TABLE app_kv (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL,
        updated_at_ms INTEGER NOT NULL
      )
    ''');

    // Initialize default tags
    await _insertDefaultTags(db);
  }

  Future<void> _upgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      final cols = await db.rawQuery('PRAGMA table_info(blood_pressure_record)');
      if (!cols.any((c) => c['name'] == 'temperature')) {
        await db.execute(
            'ALTER TABLE blood_pressure_record ADD COLUMN temperature REAL');
      }
    }
  }

  Future<void> _insertDefaultTags(Database db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final tags = [
      {'name': '咖啡', 'color': 0xFF795548}, // Brown
      {'name': '运动', 'color': 0xFF4CAF50}, // Green
      {'name': '服药', 'color': 0xFF2196F3}, // Blue
      {'name': '熬夜', 'color': 0xFF9C27B0}, // Purple
    ];

    for (var tag in tags) {
      await db.insert('tag', {
        'name': tag['name'],
        'color': tag['color'],
        'created_at_ms': now,
      });
    }
  }

  // --- CRUD Operations for BloodPressureRecord ---

  Future<int> createRecord(BloodPressureRecord record) async {
    final db = await instance.database;
    return await db.insert('blood_pressure_record', record.toMap());
  }

  Future<BloodPressureRecord?> readRecord(int id) async {
    final db = await instance.database;
    final maps = await db.query(
      'blood_pressure_record',
      columns: null,
      where: 'id = ?',
      whereArgs: [id],
    );

    if (maps.isNotEmpty) {
      return BloodPressureRecord.fromMap(maps.first);
    } else {
      return null;
    }
  }

  Future<List<BloodPressureRecord>> readAllRecords() async {
    final db = await instance.database;
    const orderBy = 'measure_time_ms DESC';
    final result = await db.query('blood_pressure_record', orderBy: orderBy);
    return result.map((json) => BloodPressureRecord.fromMap(json)).toList();
  }

  Future<int> updateRecord(BloodPressureRecord record) async {
    final db = await instance.database;
    return db.update(
      'blood_pressure_record',
      record.toMap(),
      where: 'id = ?',
      whereArgs: [record.id],
    );
  }

  Future<int> deleteRecord(int id) async {
    final db = await instance.database;
    return await db.delete(
      'blood_pressure_record',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<int> countDistinctRecordDays({
    required int startMs,
    required int endMs,
    int? tagId,
    String? keyword,
  }) async {
    final db = await instance.database;
    final kw = (keyword ?? '').trim();
    final hasKw = kw.isNotEmpty;

    final args = <Object?>[startMs, endMs];
    final where = <String>['r.measure_time_ms >= ?', 'r.measure_time_ms <= ?'];

    final join = <String>[];
    if (tagId != null) {
      join.add('INNER JOIN record_tag rt ON r.id = rt.record_id');
      where.add('rt.tag_id = ?');
      args.add(tagId);
    }

    if (hasKw) {
      where.add('(r.note LIKE ? OR CAST(r.id AS TEXT) LIKE ?)');
      final like = '%$kw%';
      args.add(like);
      args.add(like);
    }

    final result = await db.rawQuery('''
      SELECT COUNT(*) AS cnt FROM (
        SELECT date(r.measure_time_ms / 1000, 'unixepoch', 'localtime') AS day
        FROM blood_pressure_record r
        ${join.join('\n')}
        WHERE ${where.join(' AND ')}
        GROUP BY day
      ) t
      ''', args);

    final v = result.first['cnt'];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  Future<List<String>> readDistinctRecordDayStringsPaged({
    required int startMs,
    required int endMs,
    required int limit,
    required int offset,
    int? tagId,
    String? keyword,
  }) async {
    final db = await instance.database;
    final kw = (keyword ?? '').trim();
    final hasKw = kw.isNotEmpty;

    final args = <Object?>[startMs, endMs];
    final where = <String>['r.measure_time_ms >= ?', 'r.measure_time_ms <= ?'];

    final join = <String>[];
    if (tagId != null) {
      join.add('INNER JOIN record_tag rt ON r.id = rt.record_id');
      where.add('rt.tag_id = ?');
      args.add(tagId);
    }

    if (hasKw) {
      where.add('(r.note LIKE ? OR CAST(r.id AS TEXT) LIKE ?)');
      final like = '%$kw%';
      args.add(like);
      args.add(like);
    }

    args.add(limit);
    args.add(offset);

    final result = await db.rawQuery('''
      SELECT date(r.measure_time_ms / 1000, 'unixepoch', 'localtime') AS day
      FROM blood_pressure_record r
      ${join.join('\n')}
      WHERE ${where.join(' AND ')}
      GROUP BY day
      ORDER BY day DESC
      LIMIT ? OFFSET ?
      ''', args);

    return result
        .map((row) => row['day']?.toString())
        .whereType<String>()
        .toList();
  }

  Future<List<BloodPressureRecord>> readRecordsInRange({
    required int startMs,
    required int endMs,
    int? tagId,
    String? keyword,
  }) async {
    final db = await instance.database;
    final kw = (keyword ?? '').trim();
    final hasKw = kw.isNotEmpty;

    final args = <Object?>[startMs, endMs];
    final where = <String>['r.measure_time_ms >= ?', 'r.measure_time_ms <= ?'];

    final join = <String>[];
    if (tagId != null) {
      join.add('INNER JOIN record_tag rt ON r.id = rt.record_id');
      where.add('rt.tag_id = ?');
      args.add(tagId);
    }

    if (hasKw) {
      where.add('(r.note LIKE ? OR CAST(r.id AS TEXT) LIKE ?)');
      final like = '%$kw%';
      args.add(like);
      args.add(like);
    }

    final result = await db.rawQuery('''
      SELECT DISTINCT r.*
      FROM blood_pressure_record r
      ${join.join('\n')}
      WHERE ${where.join(' AND ')}
      ORDER BY r.measure_time_ms DESC
      ''', args);

    return result.map((json) => BloodPressureRecord.fromMap(json)).toList();
  }

  // --- Tag Operations ---

  Future<List<Tag>> getAllTags() async {
    final db = await instance.database;
    final result = await db.query('tag', orderBy: 'id ASC');
    return result.map((json) => Tag.fromMap(json)).toList();
  }

  Future<int> createTag(Tag tag) async {
    final db = await instance.database;
    return await db.insert('tag', tag.toMap());
  }

  Future<int> updateTag(Tag tag) async {
    final db = await instance.database;
    return await db.update(
      'tag',
      tag.toMap(),
      where: 'id = ?',
      whereArgs: [tag.id],
    );
  }

  Future<int> deleteTag(int id) async {
    final db = await instance.database;
    return await db.delete('tag', where: 'id = ?', whereArgs: [id]);
  }

  // --- Record-Tag Operations ---

  Future<void> addTagToRecord(int recordId, int tagId) async {
    final db = await instance.database;
    await db.insert('record_tag', {'record_id': recordId, 'tag_id': tagId});
  }

  Future<List<Tag>> getTagsForRecord(int recordId) async {
    final db = await instance.database;
    final result = await db.rawQuery(
      '''
      SELECT t.* FROM tag t
      INNER JOIN record_tag rt ON t.id = rt.tag_id
      WHERE rt.record_id = ?
    ''',
      [recordId],
    );

    return result.map((json) => Tag.fromMap(json)).toList();
  }

  Future<void> setTagsForRecord(int recordId, List<int> tagIds) async {
    final db = await instance.database;

    await db.delete(
      'record_tag',
      where: 'record_id = ?',
      whereArgs: [recordId],
    );

    if (tagIds.isEmpty) {
      return;
    }

    final batch = db.batch();
    for (final tagId in tagIds) {
      batch.insert('record_tag', {
        'record_id': recordId,
        'tag_id': tagId,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await batch.commit(noResult: true);
  }

  // --- Key-value settings (WebDAV config etc.) ---

  Future<String?> getKv(String key) async {
    final db = await instance.database;
    final rows = await db.query(
      'app_kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  Future<void> setKv(String key, String value) async {
    final db = await instance.database;
    await db.insert('app_kv', {
      'key': key,
      'value': value,
      'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // --- Full backup / restore (WebDAV) ---

  /// Everything needed to recreate the data: records, tags and their links.
  Future<Map<String, dynamic>> exportAll() async {
    final db = await instance.database;
    final records = await db.query(
      'blood_pressure_record',
      orderBy: 'measure_time_ms ASC',
    );
    final tags = await db.query('tag', orderBy: 'id ASC');
    final links = await db.query('record_tag');
    // Non-secret settings worth carrying across devices (report periods and
    // the temperature-line toggle). WebDAV credentials are never included.
    final settings = <String, String>{};
    for (final key in const ['report_periods', 'report_show_temp']) {
      final value = await getKv(key);
      if (value != null) settings[key] = value;
    }
    return {
      'app': 'my_blood_pressure',
      'backup_version': 1,
      'exported_at': DateTime.now().toIso8601String(),
      'records': records,
      'tags': tags,
      'record_tags': links,
      'settings': settings,
    };
  }

  static const _kSnapshot = 'pre_restore_snapshot';
  static const _kSnapshotMs = 'pre_restore_snapshot_ms';

  /// When the automatic pre-restore snapshot was taken, if one exists.
  Future<DateTime?> preRestoreSnapshotTime() async {
    final ms = int.tryParse(await getKv(_kSnapshotMs) ?? '');
    if (ms == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Undo the last restore/import by putting back the snapshot taken just
  /// before it. The data being replaced becomes the new snapshot, so this
  /// can be toggled. Returns the number of records put back, or null when
  /// there is no snapshot.
  Future<int?> restorePreRestoreSnapshot() async {
    final raw = await getKv(_kSnapshot);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    return replaceAll(decoded);
  }

  /// Replace all records/tags with the contents of a backup produced by
  /// [exportAll]. The WebDAV config in app_kv is left untouched; report
  /// settings carried in the backup are applied. Returns the number of
  /// records actually restored.
  ///
  /// Safety: a backup with no valid records is rejected before anything is
  /// touched, and the current data is snapshotted first (see
  /// [restorePreRestoreSnapshot]) so a wrong restore can be undone.
  Future<int> replaceAll(Map<String, dynamic> backup) async {
    bool validRecord(Map<String, dynamic> r) {
      final sys = r['systolic'];
      final dia = r['diastolic'];
      final time = r['measure_time_ms'];
      return sys is num &&
          dia is num &&
          time is num &&
          sys >= 30 &&
          sys <= 300 &&
          dia >= 20 &&
          dia <= 250 &&
          time > 0;
    }

    final records = (backup['records'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where(validRecord)
        .toList();
    if (records.isEmpty) {
      throw const FormatException('备份里没有有效记录，已取消，本机数据未改动');
    }
    final tags = (backup['tags'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .where((t) => t['name'] != null)
        .toList();
    final links = (backup['record_tags'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final settings = backup['settings'] is Map
        ? Map<String, dynamic>.from(backup['settings'] as Map)
        : const <String, dynamic>{};

    // Snapshot the current data before replacing it (only when there is
    // something worth keeping, so an empty install cannot clobber the
    // snapshot from a real restore).
    final current = await exportAll();
    if ((current['records'] as List).isNotEmpty) {
      await setKv(_kSnapshot, jsonEncode(current));
      await setKv(
        _kSnapshotMs,
        DateTime.now().millisecondsSinceEpoch.toString(),
      );
    }

    final db = await instance.database;
    var inserted = 0;
    await db.transaction((txn) async {
      await txn.delete('record_tag');
      await txn.delete('blood_pressure_record');
      await txn.delete('tag');
      for (final tag in tags) {
        await txn.insert('tag', {
          'id': tag['id'],
          'name': tag['name'],
          'color': tag['color'],
          'created_at_ms':
              tag['created_at_ms'] ?? DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      for (final record in records) {
        final rowId = await txn.insert('blood_pressure_record', {
          'id': record['id'],
          'systolic': (record['systolic'] as num).toInt(),
          'diastolic': (record['diastolic'] as num).toInt(),
          'heart_rate': (record['heart_rate'] as num?)?.toInt(),
          'measure_time_ms': (record['measure_time_ms'] as num).toInt(),
          'note': record['note'],
          'temperature': (record['temperature'] as num?)?.toDouble(),
          'created_at_ms': record['created_at_ms'] ?? record['measure_time_ms'],
          'updated_at_ms': record['updated_at_ms'] ?? record['measure_time_ms'],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        if (rowId != 0) inserted++;
      }
      for (final link in links) {
        await txn.insert('record_tag', {
          'record_id': link['record_id'],
          'tag_id': link['tag_id'],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      for (final key in const ['report_periods', 'report_show_temp']) {
        final value = settings[key];
        if (value is String) {
          await txn.insert('app_kv', {
            'key': key,
            'value': value,
            'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
    return inserted;
  }

  /// record_id -> tag names, for report detail lines.
  Future<Map<int, List<String>>> getAllRecordTagNames() async {
    final db = await instance.database;
    final rows = await db.rawQuery('''
      SELECT rt.record_id AS rid, t.name AS name
      FROM record_tag rt INNER JOIN tag t ON t.id = rt.tag_id
      ORDER BY t.id ASC
    ''');
    final result = <int, List<String>>{};
    for (final r in rows) {
      result.putIfAbsent(r['rid'] as int, () => []).add(r['name'] as String);
    }
    return result;
  }

  Future<void> updateRecordTemperature(int id, double temperature) async {
    final db = await instance.database;
    await db.update('blood_pressure_record', {'temperature': temperature},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> close() async {
    final db = await instance.database;
    db.close();
  }
}
