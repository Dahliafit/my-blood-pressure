import 'dart:convert';
import 'dart:io';

import 'package:my_blood_pressure/models/blood_pressure_record.dart';
import 'package:flutter/services.dart';
import 'package:my_blood_pressure/services/database_helper.dart';

/// 气温服务：用 Open-Meteo 的免费逐小时数据（无需密钥）取测量时刻的气温，
/// 存进记录的 temperature 字段。只用手机粗略定位的当地气温，
/// 没有默认地点：拿不到定位就不填气温，绝不猜一个地区。
///
/// 历史数据走 archive 接口（约有 5 天延迟），最近几天走 forecast 接口的
/// past_days，两边合并后按最接近的整点取值。
class WeatherService {
  WeatherService._();

  static String _dateStr(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _hourKey(DateTime t) =>
      '${_dateStr(t)}T${t.hour.toString().padLeft(2, '0')}:00';

  /// Hourly temperatures between [start] and [end] (inclusive days),
  /// keyed by 'yyyy-MM-ddTHH:00' local time.
  static Future<Map<String, double>> fetchHourly(
      DateTime start, DateTime end,
      {required double lat, required double lon}) async {
    final result = <String, double>{};
    final today = DateTime.now();
    final todayDay = DateTime(today.year, today.month, today.day);

    // Archive covers up to roughly 5 days ago.
    final archiveEnd = todayDay.subtract(const Duration(days: 5));
    if (!start.isAfter(archiveEnd)) {
      final e = end.isAfter(archiveEnd) ? archiveEnd : end;
      result.addAll(await _fetch(
        'https://archive-api.open-meteo.com/v1/archive'
        '?latitude=$lat&longitude=$lon'
        '&start_date=${_dateStr(start)}&end_date=${_dateStr(e)}'
        '&hourly=temperature_2m&timezone=auto',
      ));
    }

    // Recent days (and today) come from the forecast API with past_days.
    final recentStart = archiveEnd.add(const Duration(days: 1));
    if (!end.isBefore(recentStart)) {
      final s = start.isAfter(recentStart) ? start : recentStart;
      var pastDays = todayDay.difference(s).inDays;
      if (pastDays < 0) pastDays = 0;
      if (pastDays > 92) pastDays = 92;
      result.addAll(await _fetch(
        'https://api.open-meteo.com/v1/forecast'
        '?latitude=$lat&longitude=$lon'
        '&hourly=temperature_2m&past_days=$pastDays&forecast_days=1'
        '&timezone=auto',
      ));
    }
    return result;
  }

  static Future<Map<String, double>> _fetch(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response =
          await request.close().timeout(const Duration(seconds: 60));
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) return {};
      final decoded = jsonDecode(text) as Map<String, dynamic>;
      final hourly = decoded['hourly'] as Map<String, dynamic>?;
      if (hourly == null) return {};
      final times = (hourly['time'] as List).cast<String>();
      final temps = hourly['temperature_2m'] as List;
      final result = <String, double>{};
      for (var i = 0; i < times.length && i < temps.length; i++) {
        final v = temps[i];
        if (v is num) result[times[i]] = v.toDouble();
      }
      return result;
    } catch (_) {
      return {};
    } finally {
      client.close(force: true);
    }
  }

  /// Temperature at the hour nearest to [time], or null if unavailable.
  static double? pickNearest(Map<String, double> hourly, DateTime time) {
    final rounded = time.minute >= 30
        ? DateTime(time.year, time.month, time.day, time.hour + 1)
        : DateTime(time.year, time.month, time.day, time.hour);
    return hourly[_hourKey(rounded)] ??
        hourly[_hourKey(DateTime(time.year, time.month, time.day, time.hour))];
  }

  static const _channel = MethodChannel('my_blood_pressure/shortcut');

  /// Phone coarse location via native LocationManager (asks permission
  /// once). Returns null when denied/unavailable.
  static Future<(double, double)?> coarseLocation() async {
    try {
      final result = await _channel
          .invokeMapMethod<String, dynamic>('getCoarseLocation')
          .timeout(const Duration(seconds: 15));
      if (result == null) return null;
      final lat = (result['lat'] as num?)?.toDouble();
      final lon = (result['lon'] as num?)?.toDouble();
      if (lat == null || lon == null) return null;
      return (lat, lon);
    } catch (_) {
      return null;
    }
  }

  /// Fetch and store the temperature for one record (best effort).
  /// Uses the phone's coarse location; no location means no temperature.
  static Future<double?> fillForRecord(int recordId, DateTime time,
      {bool useDeviceLocation = true}) async {
    if (!useDeviceLocation) return null;
    final loc = await coarseLocation();
    if (loc == null) return null;
    final lat = loc.$1;
    final lon = loc.$2;
    final day = DateTime(time.year, time.month, time.day);
    final hourly = await fetchHourly(day, day, lat: lat, lon: lon);
    final temp = pickNearest(hourly, time);
    if (temp != null) {
      await DatabaseHelper.instance.updateRecordTemperature(recordId, temp);
    }
    return temp;
  }

  /// Backfill temperature for every record that lacks it, using the
  /// phone's current coarse location. Returns how many were filled,
  /// or -1 when no location is available.
  static Future<int> backfillMissing(
      List<BloodPressureRecord> records) async {
    final missing =
        records.where((r) => r.temperature == null && r.id != null).toList();
    if (missing.isEmpty) return 0;
    final loc = await coarseLocation();
    if (loc == null) return -1;
    missing.sort((a, b) => a.measureTimeMs.compareTo(b.measureTimeMs));

    var filled = 0;
    // Fetch in chunks of at most ~1 year to keep requests small.
    var chunkStart =
        DateTime.fromMillisecondsSinceEpoch(missing.first.measureTimeMs);
    chunkStart = DateTime(chunkStart.year, chunkStart.month, chunkStart.day);
    while (true) {
      final chunkEnd = chunkStart.add(const Duration(days: 364));
      final inChunk = missing.where((r) {
        final t = DateTime.fromMillisecondsSinceEpoch(r.measureTimeMs);
        return !t.isBefore(chunkStart) &&
            t.isBefore(chunkEnd.add(const Duration(days: 1)));
      }).toList();
      if (inChunk.isNotEmpty) {
        final last =
            DateTime.fromMillisecondsSinceEpoch(inChunk.last.measureTimeMs);
        final hourly = await fetchHourly(
            chunkStart, DateTime(last.year, last.month, last.day),
            lat: loc.$1, lon: loc.$2);
        for (final r in inChunk) {
          final t = DateTime.fromMillisecondsSinceEpoch(r.measureTimeMs);
          final temp = pickNearest(hourly, t);
          if (temp != null) {
            await DatabaseHelper.instance
                .updateRecordTemperature(r.id!, temp);
            filled++;
          }
        }
      }
      final lastTime =
          DateTime.fromMillisecondsSinceEpoch(missing.last.measureTimeMs);
      if (!chunkEnd.isBefore(lastTime)) break;
      chunkStart = chunkEnd.add(const Duration(days: 1));
    }
    return filled;
  }
}
