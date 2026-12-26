import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:my_blood_pressure/providers/record_provider.dart';
import 'package:my_blood_pressure/screens/dashboard_screen.dart';
import 'package:my_blood_pressure/screens/report_screen.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  String _formatLastUpdated(int lastUpdated) {
    final now = DateTime.now();
    final updatedAt = DateTime.fromMillisecondsSinceEpoch(lastUpdated);
    final diff = now.difference(updatedAt);
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes}分钟前更新';
    }
    if (diff.inHours < 24) {
      return '${diff.inHours}小时前更新';
    }
    return '${diff.inDays}天前更新';
  }

  Widget _buildLegendItem(Color color, String text) {
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          text,
          style: GoogleFonts.notoSans(
            textStyle: const TextStyle(fontSize: 10, color: Colors.grey),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      backgroundColor: Colors.grey[50],
      body: SafeArea(
        child: Column(
          children: [
            // Header
            _buildHeader(),
            // Main Content
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(
                  bottom: 100,
                ), // Space for FAB and BottomBar
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    _buildSummaryCard(ref),
                    const SizedBox(height: 32),
                    _buildWeeklyTrend(context, ref),
                    const SizedBox(height: 32),
                    _buildRecentRecords(ref),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '早上好，',
                style: GoogleFonts.notoSans(
                  textStyle: const TextStyle(color: Colors.grey, fontSize: 14),
                ),
              ),
              Text(
                '耳朵Strive',
                style: GoogleFonts.notoSans(
                  textStyle: const TextStyle(
                    color: Colors.black,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.grey[200],
              shape: BoxShape.circle,
              border: Border.all(color: Colors.grey[100]!),
              image: const DecorationImage(
                image: AssetImage('assets/images/avatar.jpg'),
                fit: BoxFit.cover,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Rule-based summary of the last 7 days' diastolic trend for the
  /// morning (6-9) and afternoon (16-19) periods. No AI needed: the
  /// judgment is averages + first-half vs second-half change.
  String _diastolicTrendSummary(List<dynamic> records) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    String periodSummary(String name, int startMin, int endMin) {
      final byDay = <int, List<int>>{};
      for (final r in records) {
        final t = DateTime.fromMillisecondsSinceEpoch(r.measureTimeMs as int);
        final di = DateTime(t.year, t.month, t.day).difference(today).inDays;
        if (di < -6 || di > 0) continue;
        final minute = t.hour * 60 + t.minute;
        if (minute >= startMin && minute < endMin) {
          byDay.putIfAbsent(di, () => []).add(r.diastolic as int);
        }
      }
      if (byDay.length < 2) return '$name数据不足';
      final daily = byDay.entries
          .map((e) => (e.key, e.value.reduce((a, b) => a + b) / e.value.length))
          .toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
      final avg = daily.map((e) => e.$2).reduce((a, b) => a + b) / daily.length;
      final half = daily.length ~/ 2;
      final firstAvg =
          daily.take(half).map((e) => e.$2).reduce((a, b) => a + b) / half;
      final lastAvg = daily.skip(half).map((e) => e.$2).reduce((a, b) => a + b) /
          (daily.length - half);
      final diff = lastAvg - firstAvg;
      final trend = diff <= -3
          ? '下降 ${diff.abs().round()}'
          : (diff >= 3 ? '上升 ${diff.round()}' : '基本稳定');
      final level = avg < 80 ? '正常范围' : (avg < 90 ? '偏高' : '明显偏高');
      return '$name低压均值 ${avg.round()}（$level），$trend';
    }

    return '近7天：${periodSummary('早上', 6 * 60, 9 * 60)}；'
        '${periodSummary('下午', 16 * 60, 19 * 60)}';
  }

  Widget _buildSummaryCard(WidgetRef ref) {
    final dailyDataAsync = ref.watch(dailyAverageProvider);
    final records = ref.watch(recordsProvider).valueOrNull ?? const [];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Container(
        height: 200,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Colors.blue[500]!, Colors.indigo[600]!],
          ),
          borderRadius: BorderRadius.circular(24),
          boxShadow: [
            BoxShadow(
              color: Colors.blue.withValues(alpha: 0.3),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Stack(
          children: [
            // Decorative Circles
            Positioned(
              top: -16,
              right: -16,
              child: Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Positioned(
              bottom: -16,
              left: -16,
              child: Container(
                width: 80,
                height: 80,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
              ),
            ),
            // Content
            dailyDataAsync.when(
              loading: () => const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
              error: (err, stack) => Center(
                child: Text(
                  'Error: $err',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              data: (data) {
                final systolic = data['systolic'] as int;
                final diastolic = data['diastolic'] as int;
                final heartRate = data['heartRate'] as int;
                final lastUpdated = data['lastUpdated'] as int?;
                final hasData = data['count'] as int > 0;

                return Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '今日平均',
                                style: GoogleFonts.notoSans(
                                  textStyle: TextStyle(
                                    color: Colors.blue[100],
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              hasData
                                  ? RichText(
                                      text: TextSpan(
                                        children: [
                                          TextSpan(
                                            text: '$systolic',
                                            style: GoogleFonts.notoSans(
                                              textStyle: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 36,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                          TextSpan(
                                            text: '/$diastolic',
                                            style: GoogleFonts.notoSans(
                                              textStyle: TextStyle(
                                                color: Colors.blue[200],
                                                fontSize: 24,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                          TextSpan(
                                            text: ' mmHg',
                                            style: GoogleFonts.notoSans(
                                              textStyle: TextStyle(
                                                color: Colors.blue[100],
                                                fontSize: 14,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  : Text(
                                      '--',
                                      style: GoogleFonts.notoSans(
                                        textStyle: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 36,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  FontAwesomeIcons.heartPulse,
                                  color: Colors.white,
                                  size: 12,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  hasData ? '$heartRate' : '--',
                                  style: GoogleFonts.notoSans(
                                    textStyle: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 2),
                            child: Icon(FontAwesomeIcons.chartLine,
                                color: Colors.white, size: 13),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              hasData
                                  ? _diastolicTrendSummary(records)
                                  : '暂无数据，记录后这里显示近7天低压趋势',
                              style: GoogleFonts.notoSans(
                                textStyle: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ),
                          if (lastUpdated != null) ...[
                            const SizedBox(width: 8),
                            Text(
                              _formatLastUpdated(lastUpdated),
                              style: GoogleFonts.notoSans(
                                textStyle: TextStyle(
                                  color: Colors.blue[100],
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWeeklyTrend(BuildContext context, WidgetRef ref) {
    final recordsAsync = ref.watch(recordsProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '周趋势',
                style: GoogleFonts.notoSans(
                  textStyle: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.black87,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  DashboardScreen.switchToReport(context);
                },
                child: Text(
                  '查看全部',
                  style: GoogleFonts.notoSans(
                    textStyle: TextStyle(
                      color: Colors.blue[500],
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.grey[100]!),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.02),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: recordsAsync.when(
              loading: () => const SizedBox(
                  height: 200,
                  child: Center(child: CircularProgressIndicator())),
              error: (err, stack) => Text('Error: $err'),
              data: (records) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _buildLegendItem(
                          const Color(0xFFF59E0B), '早上 6:00-9:00'),
                      const SizedBox(width: 12),
                      _buildLegendItem(
                          const Color(0xFF7C3AED), '下午 16:00-19:00'),
                    ],
                  ),
                  const SizedBox(height: 4),
                  const Text('高压',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.black54)),
                  HomeTrendBoxChart(
                      records: records, systolic: true, height: 150, days: 14),
                  const Text('低压',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.black54)),
                  HomeTrendBoxChart(
                      records: records, systolic: false, height: 150, days: 14),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentRecords(WidgetRef ref) {
    final recentRecordsAsync = ref.watch(recentRecordsProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '最近记录',
            style: GoogleFonts.notoSans(
              textStyle: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Colors.black87,
              ),
            ),
          ),
          const SizedBox(height: 12),
          recentRecordsAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, stack) => Text('Error: $err'),
            data: (records) {
              if (records.isEmpty) {
                return const Text('暂无记录');
              }
              return Column(
                children: records.map((item) {
                  final r = item.record;
                  final date = DateTime.fromMillisecondsSinceEpoch(
                    r.measureTimeMs,
                  );
                  final isToday =
                      date.day == DateTime.now().day &&
                      date.month == DateTime.now().month &&
                      date.year == DateTime.now().year;

                  final timeStr = DateFormat('HH:mm').format(date);
                  final displayTime = isToday
                      ? '今天, $timeStr'
                      : DateFormat('MM月dd日, HH:mm', 'zh_CN').format(date);
                  final isDay = date.hour >= 6 && date.hour < 18;

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _buildRecordItem(
                      sys: r.systolic,
                      dia: r.diastolic,
                      time: displayTime,
                      pulse: r.heartRate ?? 0,
                      temperature: r.temperature,
                      isDay: isDay,
                      tags: item.tags.map((t) => t.name).toList(),
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildRecordItem({
    required int sys,
    required int dia,
    required String time,
    required int pulse,
    double? temperature,
    required bool isDay,
    List<String> tags = const [],
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey[100]!),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: isDay ? Colors.blue[50] : Colors.indigo[50],
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  isDay ? FontAwesomeIcons.sun : FontAwesomeIcons.moon,
                  color: isDay ? Colors.blue[500] : Colors.indigo[500],
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$sys/$dia',
                    style: GoogleFonts.notoSans(
                      textStyle: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                  ),
                  Text(
                    time,
                    style: GoogleFonts.notoSans(
                      textStyle: const TextStyle(
                        fontSize: 12,
                        color: Colors.grey,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Row(
                children: [
                  const Icon(
                    FontAwesomeIcons.heartPulse,
                    color: Colors.red,
                    size: 10,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$pulse',
                    style: GoogleFonts.notoSans(
                      textStyle: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: Colors.black54,
                      ),
                    ),
                  ),
                ],
              ),
              if (temperature != null) ...[
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(FontAwesomeIcons.temperatureHalf,
                        color: Colors.grey, size: 10),
                    const SizedBox(width: 4),
                    Text('${temperature.toStringAsFixed(1)}°C',
                        style: const TextStyle(
                            fontSize: 12, color: Colors.black54)),
                  ],
                ),
              ],
              if (tags.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  alignment: WrapAlignment.end,
                  children: tags.map((tag) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.grey[100],
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        tag,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.grey,
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
