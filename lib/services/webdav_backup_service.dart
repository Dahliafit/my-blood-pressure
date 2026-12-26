import 'dart:convert';
import 'dart:io';

import 'package:csv/csv.dart';
import 'package:my_blood_pressure/services/database_helper.dart';

/// WebDAV backup/restore for the blood-pressure data.
///
/// The user fills in a WebDAV directory URL (e.g. a NAS, 坚果云, Nextcloud)
/// plus username/password in Settings. Backup uploads one JSON file;
/// restore downloads it and replaces the local records/tags.
///
/// Config is stored in the app's own app_kv table. Note the password is
/// kept in plain text inside the app-private database, same as most
/// WebDAV clients do locally; it is only ever sent to the user's server.
class WebDavConfig {
  final String url;
  final String username;
  final String password;

  const WebDavConfig({
    required this.url,
    required this.username,
    required this.password,
  });

  bool get isConfigured => url.trim().isNotEmpty;

  /// The actual backup file URL. If the user pasted a full .json file URL
  /// it is used as-is; otherwise the file lives inside the given directory.
  Uri get backupFileUri {
    var base = url.trim();
    if (base.toLowerCase().endsWith('.json')) return Uri.parse(base);
    if (!base.endsWith('/')) base = '$base/';
    // 坚果云的 /dav/ 根目录不是真实文件夹，直接往里 PUT 文件会 404，
    // 必须写进一个同步文件夹（默认「我的坚果云」）。
    final parsed = Uri.tryParse(base);
    if (parsed != null &&
        parsed.host.endsWith('jianguoyun.com') &&
        (parsed.path == '/dav/' || parsed.path == '/dav')) {
      base = '${base}我的坚果云/';
    }
    return Uri.parse('${base}my_blood_pressure_backup.json');
  }
}

class WebDavBackupService {
  WebDavBackupService._();

  static const _kUrl = 'webdav_url';
  static const _kUser = 'webdav_username';
  static const _kPass = 'webdav_password';
  static const _kLastBackup = 'webdav_last_backup_ms';

  static Future<WebDavConfig> loadConfig() async {
    final db = DatabaseHelper.instance;
    return WebDavConfig(
      url: await db.getKv(_kUrl) ?? '',
      username: await db.getKv(_kUser) ?? '',
      password: await db.getKv(_kPass) ?? '',
    );
  }

  static Future<void> saveConfig(WebDavConfig config) async {
    final db = DatabaseHelper.instance;
    await db.setKv(_kUrl, config.url.trim());
    await db.setKv(_kUser, config.username.trim());
    await db.setKv(_kPass, config.password);
  }

  static Future<DateTime?> lastBackupTime() async {
    final raw = await DatabaseHelper.instance.getKv(_kLastBackup);
    final ms = int.tryParse(raw ?? '');
    if (ms == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// Upload the full backup JSON. Returns the number of records backed up.
  static Future<int> backup(WebDavConfig config) async {
    final data = await DatabaseHelper.instance.exportAll();
    if ((data['records'] as List).isEmpty) {
      // Never let an empty install overwrite a good backup on the server.
      throw const WebDavException('本机没有记录，已取消备份，避免覆盖服务器上的备份');
    }
    final body = utf8.encode(jsonEncode(data));
    final uri = config.backupFileUri;

    // Best effort: create the parent directory first (ignored if it exists).
    final parent = uri.replace(
      pathSegments: [...uri.pathSegments.take(uri.pathSegments.length - 1), ''],
    );
    try {
      await _request(config, 'MKCOL', parent);
    } catch (_) {
      // Directory may already exist or the server may not allow MKCOL here.
    }

    final status = await _request(
      config,
      'PUT',
      uri,
      body: body,
      contentType: 'application/json; charset=utf-8',
    );
    if (status == 404) {
      throw const WebDavException(
        '上传失败（HTTP 404）：目标文件夹不存在。坚果云请填到具体文件夹，如 https://dav.jianguoyun.com/dav/我的坚果云/',
      );
    }
    if (status < 200 || status >= 300) {
      throw WebDavException('上传失败（HTTP $status），请检查地址和账号');
    }
    await DatabaseHelper.instance.setKv(
      _kLastBackup,
      DateTime.now().millisecondsSinceEpoch.toString(),
    );
    return (data['records'] as List).length;
  }

  /// Download the backup and replace local records/tags with it.
  /// Returns the number of records restored.
  static Future<int> restore(WebDavConfig config) async {
    final uri = config.backupFileUri;
    final (status, bytes) = await _requestBytes(config, 'GET', uri);
    if (status == 404) {
      throw const WebDavException('服务器上还没有备份文件，请先备份一次');
    }
    if (status < 200 || status >= 300) {
      throw WebDavException('下载失败（HTTP $status），请检查地址和账号');
    }
    final text = utf8.decode(bytes);
    return importBackupText(text);
  }

  /// Import backup content from text: either this app's backup JSON or a
  /// CSV exported by the old version (Settings → 导出 CSV). Replaces all
  /// local records. Returns the number of records imported.
  static Future<int> importBackupText(String text) async {
    final trimmed = text.replaceFirst('\uFEFF', '').trim();
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic> || decoded['records'] is! List) {
        throw const WebDavException('备份文件格式不正确');
      }
      return DatabaseHelper.instance.replaceAll(decoded);
    }
    return _importCsv(trimmed);
  }

  static Future<int> _importCsv(String text) async {
    final rows = const CsvToListConverter(
      shouldParseNumbers: false,
    ).convert(text);
    if (rows.length < 2) {
      throw const WebDavException('CSV 里没有记录');
    }
    final header = rows.first.map((e) => e.toString().trim()).toList();
    int col(String name) => header.indexWhere(
      (h) => h.toLowerCase().startsWith(name.toLowerCase()),
    );
    final iDate = col('Date');
    final iTime = col('Time');
    final iSys = col('Systolic');
    final iDia = col('Diastolic');
    final iHr = col('Heart');
    final iNote = col('Note');
    final iTags = col('Tags');
    final iTemp = col('Temperature');
    if (iDate < 0 || iSys < 0 || iDia < 0) {
      throw const WebDavException('CSV 格式不正确（缺少日期/收缩压/舒张压列）');
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final records = <Map<String, dynamic>>[];
    final tagNames = <String>{};
    final recordTagNames = <int, List<String>>{};
    var nextId = 1;
    for (final row in rows.skip(1)) {
      String cell(int i) =>
          (i >= 0 && i < row.length) ? row[i].toString().trim() : '';
      final sys = int.tryParse(cell(iSys));
      final dia = int.tryParse(cell(iDia));
      if (sys == null || dia == null) continue;
      final dateTime = DateTime.tryParse(
        '${cell(iDate)} ${iTime >= 0 && cell(iTime).isNotEmpty ? cell(iTime) : '00:00'}',
      );
      if (dateTime == null) continue;
      final id = nextId++;
      records.add({
        'id': id,
        'systolic': sys,
        'diastolic': dia,
        'heart_rate': int.tryParse(cell(iHr)),
        'measure_time_ms': dateTime.millisecondsSinceEpoch,
        'note': cell(iNote).isEmpty ? null : cell(iNote),
        'temperature': double.tryParse(cell(iTemp)),
        'created_at_ms': dateTime.millisecondsSinceEpoch,
        'updated_at_ms': dateTime.millisecondsSinceEpoch,
      });
      final names = cell(
        iTags,
      ).split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      if (names.isNotEmpty) {
        recordTagNames[id] = names;
        tagNames.addAll(names);
      }
    }
    if (records.isEmpty) {
      throw const WebDavException('CSV 里没有可导入的记录');
    }

    final tagList = tagNames.toList();
    final tagIds = {for (var i = 0; i < tagList.length; i++) tagList[i]: i + 1};
    return DatabaseHelper.instance.replaceAll({
      'records': records,
      'tags': [
        for (final name in tagList)
          {
            'id': tagIds[name],
            'name': name,
            'color': null,
            'created_at_ms': now,
          },
      ],
      'record_tags': [
        for (final entry in recordTagNames.entries)
          for (final name in entry.value)
            {'record_id': entry.key, 'tag_id': tagIds[name]},
      ],
    });
  }

  static Future<int> _request(
    WebDavConfig config,
    String method,
    Uri uri, {
    List<int>? body,
    String? contentType,
  }) async {
    final (status, _) = await _requestBytes(
      config,
      method,
      uri,
      body: body,
      contentType: contentType,
    );
    return status;
  }

  static Future<(int, List<int>)> _requestBytes(
    WebDavConfig config,
    String method,
    Uri uri, {
    List<int>? body,
    String? contentType,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.openUrl(method, uri);
      if (config.username.isNotEmpty) {
        final credentials = base64Encode(
          utf8.encode('${config.username}:${config.password}'),
        );
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic $credentials',
        );
      }
      if (contentType != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, contentType);
      }
      if (body != null) {
        request.headers.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      final bytes = await response.fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw const WebDavException('账号或密码不正确（HTTP 401/403）');
      }
      return (response.statusCode, bytes);
    } on WebDavException {
      rethrow;
    } on SocketException catch (e) {
      throw WebDavException('连不上服务器：${e.message}');
    } on HandshakeException {
      throw const WebDavException('HTTPS 证书校验失败，请检查服务器证书');
    } catch (e) {
      throw WebDavException('网络请求失败：$e');
    } finally {
      client.close(force: true);
    }
  }
}

class WebDavException implements Exception {
  final String message;
  const WebDavException(this.message);

  @override
  String toString() => message;
}
