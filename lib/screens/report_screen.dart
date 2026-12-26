import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:my_blood_pressure/models/blood_pressure_record.dart';
import 'package:my_blood_pressure/providers/record_provider.dart';
import 'package:my_blood_pressure/services/database_helper.dart';
import 'package:my_blood_pressure/services/weather_service.dart';

/// record_id -> tag names; refreshes whenever records change.
final recordTagNamesProvider =
    FutureProvider<Map<int, List<String>>>((ref) async {
  ref.watch(recordsProvider);
  return DatabaseHelper.instance.getAllRecordTagNames();
});

/// 报表页：按自定义时间段，把每一天该时段内的高压/低压画成箱形图。
///
/// 默认三个时段：早上 6:00-9:00、中午 11:30-14:30、下午 16:00-19:00，
/// 可点时段标签修改名称和起止时间，也可增删（最多 5 个），设置保存在本地。
/// 日期范围默认最近 7 天，可自定义起止日期。
/// 上图高压、下图低压；横轴为日期，每天并排各时段的箱子。
/// 点任意箱子，下方显示该箱的最大/最小/四分位/中位/平均/次数。

/// stats[dayIndex][visiblePeriodSlot], null when no record in that slot.
List<List<_BoxStats?>> computeBoxStats(
  List<BloodPressureRecord> records,
  DateTime startDay,
  List<DateTime> days,
  List<_Period> periods,
  List<int> visibleIndices,
  bool systolic,
) {
  final buckets = List.generate(days.length,
      (_) => List.generate(visibleIndices.length, (_) => <BloodPressureRecord>[]));
  for (final r in records) {
    final t = DateTime.fromMillisecondsSinceEpoch(r.measureTimeMs);
    final day = DateTime(t.year, t.month, t.day);
    final di = day.difference(startDay).inDays;
    if (di < 0 || di >= days.length) continue;
    final minute = t.hour * 60 + t.minute;
    for (var slot = 0; slot < visibleIndices.length; slot++) {
      final p = periods[visibleIndices[slot]];
      if (minute >= p.startMin && minute < p.endMin) {
        buckets[di][slot].add(r);
      }
    }
  }
  return List.generate(
      days.length,
      (di) => List.generate(visibleIndices.length, (slot) {
            final recs = buckets[di][slot]
              ..sort((a, b) => a.measureTimeMs.compareTo(b.measureTimeMs));
            if (recs.isEmpty) return null;
            final v = recs
                .map((r) => (systolic ? r.systolic : r.diastolic).toDouble())
                .toList()
              ..sort();
            return _BoxStats(days[di], visibleIndices[slot], v, recs);
          }));
}

class ReportScreen extends ConsumerStatefulWidget {
  const ReportScreen({super.key});

  @override
  ConsumerState<ReportScreen> createState() => _ReportScreenState();
}

class _Period {
  String name;
  int startMin; // minutes since midnight
  int endMin;
  bool visible;
  _Period(this.name, this.startMin, this.endMin, {this.visible = true});

  Map<String, dynamic> toJson() =>
      {'name': name, 'start': startMin, 'end': endMin, 'visible': visible};
  factory _Period.fromJson(Map<String, dynamic> j) => _Period(
        j['name'] as String? ?? '时段',
        (j['start'] as num).toInt(),
        (j['end'] as num).toInt(),
        visible: j['visible'] as bool? ?? true,
      );

  String get label =>
      '$name ${_fmt(startMin)}-${_fmt(endMin)}';
  static String _fmt(int m) =>
      '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}

const _periodColors = [
  Color(0xFFF59E0B), // orange
  Color(0xFF0D9488), // teal
  Color(0xFF7C3AED), // purple
  Color(0xFF2563EB), // blue
  Color(0xFFDB2777), // pink
];

class _BoxStats {
  final DateTime day;
  final int periodIndex; // index into the full period list
  final List<double> values; // sorted
  final List<BloodPressureRecord> records; // measurements in this slot
  _BoxStats(this.day, this.periodIndex, this.values, this.records);

  double? get avgTemp {
    final temps =
        records.map((r) => r.temperature).whereType<double>().toList();
    if (temps.isEmpty) return null;
    return temps.reduce((a, b) => a + b) / temps.length;
  }

  double get min => values.first;
  double get max => values.last;
  double get mean => values.reduce((a, b) => a + b) / values.length;
  double quantile(double q) {
    if (values.length == 1) return values.first;
    final pos = q * (values.length - 1);
    final lo = pos.floor();
    final hi = pos.ceil();
    if (lo == hi) return values[lo];
    return values[lo] + (values[hi] - values[lo]) * (pos - lo);
  }

  double get q1 => quantile(0.25);
  double get median => quantile(0.5);
  double get q3 => quantile(0.75);
}

class _Selection {
  final bool isSystolic;
  final _BoxStats stats;
  const _Selection(this.isSystolic, this.stats);
}

class _ReportScreenState extends ConsumerState<ReportScreen> {
  static const _kvKey = 'report_periods';

  List<_Period> _periods = [
    _Period('早上', 6 * 60, 9 * 60),
    _Period('中午', 11 * 60 + 30, 14 * 60 + 30),
    _Period('下午', 16 * 60, 19 * 60),
  ];
  late DateTime _startDay;
  late DateTime _endDay;
  _Selection? _selection;
  bool _showTemp = true;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _endDay = DateTime(now.year, now.month, now.day);
    _startDay = _endDay.subtract(const Duration(days: 6));
    _loadPeriods();
    DatabaseHelper.instance.getKv('report_show_temp').then((v) {
      if (v != null && mounted) setState(() => _showTemp = v == '1');
    });
  }

  Future<void> _loadPeriods() async {
    final raw = await DatabaseHelper.instance.getKv(_kvKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = (jsonDecode(raw) as List)
          .map((e) => _Period.fromJson(e as Map<String, dynamic>))
          .toList();
      if (list.isNotEmpty && mounted) setState(() => _periods = list);
    } catch (_) {
      // Keep defaults on corrupt config.
    }
  }

  Future<void> _savePeriods() async {
    await DatabaseHelper.instance
        .setKv(_kvKey, jsonEncode(_periods.map((p) => p.toJson()).toList()));
  }

  List<DateTime> get _days {
    final days = <DateTime>[];
    var d = _startDay;
    while (!d.isAfter(_endDay)) {
      days.add(d);
      d = d.add(const Duration(days: 1));
    }
    return days;
  }

  List<int> get _visibleIndices => [
        for (var i = 0; i < _periods.length; i++)
          if (_periods[i].visible) i
      ];

  List<List<_BoxStats?>> _compute(
          List<BloodPressureRecord> records, bool systolic) =>
      computeBoxStats(
          records, _startDay, _days, _periods, _visibleIndices, systolic);

  void _setRangeDays(int days) {
    final now = DateTime.now();
    setState(() {
      _endDay = DateTime(now.year, now.month, now.day);
      _startDay = _endDay.subtract(Duration(days: days - 1));
      _selection = null;
    });
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: DateTimeRange(start: _startDay, end: _endDay),
      helpText: '选择起止日期',
    );
    if (picked == null) return;
    setState(() {
      _startDay =
          DateTime(picked.start.year, picked.start.month, picked.start.day);
      _endDay = DateTime(picked.end.year, picked.end.month, picked.end.day);
      _selection = null;
    });
  }

  Future<void> _editPeriod(int? index) async {
    final isNew = index == null;
    final period = isNew
        ? _Period('时段${_periods.length + 1}', 20 * 60, 22 * 60)
        : _Period(_periods[index].name, _periods[index].startMin,
            _periods[index].endMin);
    final nameCtrl = TextEditingController(text: period.name);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(isNew ? '添加时间段' : '编辑时间段'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: '名称'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () async {
                        final t = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay(
                              hour: period.startMin ~/ 60,
                              minute: period.startMin % 60),
                        );
                        if (t != null) {
                          setLocal(
                              () => period.startMin = t.hour * 60 + t.minute);
                        }
                      },
                      child: Text('开始 ${_Period._fmt(period.startMin)}'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () async {
                        final t = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay(
                              hour: period.endMin ~/ 60,
                              minute: period.endMin % 60),
                        );
                        if (t != null) {
                          setLocal(
                              () => period.endMin = t.hour * 60 + t.minute);
                        }
                      },
                      child: Text('结束 ${_Period._fmt(period.endMin)}'),
                    ),
                  ),
                ],
              ),
              if (period.endMin <= period.startMin)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('结束时间要晚于开始时间',
                      style: TextStyle(color: Colors.red, fontSize: 12)),
                ),
            ],
          ),
          actions: [
            if (!isNew && _periods.length > 1)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'delete'),
                child:
                    const Text('删除', style: TextStyle(color: Colors.red)),
              ),
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            TextButton(
              onPressed: period.endMin <= period.startMin
                  ? null
                  : () => Navigator.pop(ctx, 'save'),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    setState(() {
      if (result == 'delete' && index != null) {
        _periods.removeAt(index);
      } else {
        period.name =
            nameCtrl.text.trim().isEmpty ? period.name : nameCtrl.text.trim();
        if (isNew) {
          _periods.add(period);
        } else {
          _periods[index] = period;
        }
      }
      _selection = null;
    });
    await _savePeriods();
  }

  @override
  Widget build(BuildContext context) {
    final recordsAsync = ref.watch(recordsProvider);
    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        title: const Text('报表'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0,
      ),
      body: recordsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('读取记录失败：$e')),
        data: (records) {
          final sysStats = _compute(records, true);
          final diaStats = _compute(records, false);
          return ListView(
            padding: const EdgeInsets.all(12),
            children: [
              _buildRangeBar(),
              const SizedBox(height: 8),
              _buildPeriodBar(),
              const SizedBox(height: 8),
              _buildTempBar(records),
              const SizedBox(height: 12),
              _chartCard(
                title: '高压（收缩压） mmHg',
                stats: sysStats,
                records: records,
                isSystolic: true,
                refLines: const [
                  (120.0, Color(0xFFF59E0B), '120'),
                  (140.0, Color(0xFFDC2626), '140'),
                ],
              ),
              const SizedBox(height: 12),
              _chartCard(
                title: '低压（舒张压） mmHg',
                stats: diaStats,
                records: records,
                isSystolic: false,
                refLines: const [
                  (80.0, Color(0xFFF59E0B), '80'),
                  (90.0, Color(0xFFDC2626), '90'),
                ],
              ),
              const SizedBox(height: 12),
              _buildDetail(),
              const SizedBox(height: 8),
              const Text(
                '箱子为四分位距（Q1-Q3），箱内横线为中位数，须线为最小-最大；'
                '橙/红虚线为参考线，细实线连接各时段中位数；同色半透明点线为该时段平均气温（右轴 °C）。'
                '点任意箱子看详细参数和每次测量的标签。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          );
        },
      ),
    );
  }

  bool _backfilling = false;

  Widget _buildTempBar(List<BloodPressureRecord> records) {
    final missing = records.where((r) => r.temperature == null).length;
    return Row(
      children: [
        Checkbox(
          value: _showTemp,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onChanged: (v) {
            setState(() => _showTemp = v ?? true);
            DatabaseHelper.instance
                .setKv('report_show_temp', _showTemp ? '1' : '0');
          },
        ),
        const Icon(FontAwesomeIcons.temperatureHalf,
            size: 14, color: Color(0xFF64748B)),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            missing == 0
                ? '气温已齐全，同色半透明点线为各时段平均气温'
                : '有 $missing 条记录缺气温（按手机粗略定位的当地当时气温补）',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ),
        if (missing > 0)
          TextButton(
            onPressed: _backfilling
                ? null
                : () async {
                    setState(() => _backfilling = true);
                    final filled =
                        await WeatherService.backfillMissing(records);
                    if (!mounted) return;
                    setState(() => _backfilling = false);
                    ref.invalidate(recordsProvider);
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text(filled > 0
                            ? '已补全 $filled 条记录的气温'
                            : filled < 0
                                ? '拿不到定位，请允许粗略定位后再补'
                                : '没取到气温，检查网络后再试')));
                  },
            child: Text(_backfilling ? '补全中…' : '补全气温'),
          ),
      ],
    );
  }

  Widget _buildRangeBar() {
    String fmt(DateTime d) => '${d.year}/${d.month}/${d.day}';
    final totalDays = _endDay.difference(_startDay).inDays + 1;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final d in [7, 14, 30])
          ChoiceChip(
            label: Text('近$d天'),
            selected: totalDays == d &&
                _endDay ==
                    DateTime(DateTime.now().year, DateTime.now().month,
                        DateTime.now().day),
            onSelected: (_) => _setRangeDays(d),
          ),
        OutlinedButton.icon(
          onPressed: _pickRange,
          icon: const Icon(FontAwesomeIcons.calendarDays, size: 14),
          label: Text('${fmt(_startDay)} - ${fmt(_endDay)}'),
        ),
      ],
    );
  }

  Widget _buildPeriodBar() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < _periods.length; i++)
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.grey[300]!),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: _periods[i].visible,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  activeColor: _periodColors[i % _periodColors.length],
                  onChanged: (v) {
                    setState(() {
                      _periods[i].visible = v ?? true;
                      _selection = null;
                    });
                    _savePeriods();
                  },
                ),
                InkWell(
                  onTap: () => _editPeriod(i),
                  child: Padding(
                    padding: const EdgeInsets.only(right: 12, top: 8, bottom: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircleAvatar(
                          backgroundColor:
                              _periodColors[i % _periodColors.length],
                          radius: 5,
                        ),
                        const SizedBox(width: 6),
                        Text(_periods[i].label,
                            style: TextStyle(
                                color: _periods[i].visible
                                    ? Colors.black87
                                    : Colors.grey)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (_periods.length < 5)
          ActionChip(
            avatar: const Icon(FontAwesomeIcons.plus, size: 12),
            label: const Text('添加时段'),
            onPressed: () => _editPeriod(null),
          ),
      ],
    );
  }

  Widget _chartCard({
    required String title,
    required List<List<_BoxStats?>> stats,
    required List<BloodPressureRecord> records,
    required bool isSystolic,
    required List<(double, Color, String)> refLines,
  }) {
    final hasData = stats.any((row) => row.any((s) => s != null));
    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey[200]!),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(title,
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                  IconButton(
                    icon: const Icon(FontAwesomeIcons.expand, size: 16),
                    tooltip: '全屏横屏查看',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        fullscreenDialog: true,
                        builder: (_) => _FullscreenChartPage(
                          title: title,
                          isSystolic: isSystolic,
                          records: records,
                          periods: _periods
                              .map((p) => _Period(p.name, p.startMin, p.endMin,
                                  visible: p.visible))
                              .toList(),
                          startDay: _startDay,
                          endDay: _endDay,
                          showTemp: _showTemp,
                          refLines: refLines,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_visibleIndices.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: Text('没有勾选显示的时间段',
                      style: TextStyle(color: Colors.grey)),
                ),
              )
            else if (!hasData)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: Text('该日期范围内、所选时段内没有记录',
                      style: TextStyle(color: Colors.grey)),
                ),
              )
            else
              _BoxChart(
                days: _days,
                stats: stats,
                periodCount: _visibleIndices.length,
                refLines: refLines,
                showTemp: _showTemp,
                selected: (_selection != null &&
                        _selection!.isSystolic == isSystolic)
                    ? _selection!.stats
                    : null,
                onTapBox: (s) =>
                    setState(() => _selection = _Selection(isSystolic, s)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetail() {
    final sel = _selection;
    if (sel == null) {
      return const Card(
        color: Colors.white,
        elevation: 0,
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('点图中的箱子，这里显示最大、最小、中位数等参数',
              style: TextStyle(color: Colors.grey)),
        ),
      );
    }
    final s = sel.stats;
    final period = _periods[s.periodIndex];
    final tagNames =
        ref.watch(recordTagNamesProvider).valueOrNull ?? const {};
    String n(double v) =>
        v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
    final items = <(String, String)>[
      ('最大', n(s.max)),
      ('最小', n(s.min)),
      ('中位数', n(s.median)),
      ('平均', s.mean.toStringAsFixed(1)),
      ('Q3（75%）', n(s.q3)),
      ('Q1（25%）', n(s.q1)),
      ('次数', '${s.values.length}'),
      if (s.avgTemp != null)
        ('平均气温', '${s.avgTemp!.toStringAsFixed(1)}°C'),
    ];
    String hhmm(int ms) {
      final t = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    return Card(
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey[200]!),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${s.day.month}月${s.day.day}日 · ${period.label} · '
              '${sel.isSystolic ? '高压' : '低压'}',
              style:
                  const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 20,
              runSpacing: 12,
              children: [
                for (final (label, value) in items)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(label,
                          style: const TextStyle(
                              fontSize: 12, color: Colors.grey)),
                      Text(value,
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w600)),
                    ],
                  ),
              ],
            ),
            const Divider(height: 24),
            const Text('该时段每次测量',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final r in s.records)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  [
                    hhmm(r.measureTimeMs),
                    '${r.systolic}/${r.diastolic} mmHg',
                    if (r.heartRate != null) '心率 ${r.heartRate}',
                    if (r.temperature != null)
                      '${r.temperature!.toStringAsFixed(1)}°C',
                    if ((tagNames[r.id] ?? const []).isNotEmpty)
                      '标签：${tagNames[r.id]!.join('、')}',
                    if (r.note != null && r.note!.isNotEmpty) '备注：${r.note}',
                  ].join('  '),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BoxChart extends StatelessWidget {
  final List<DateTime> days;
  final List<List<_BoxStats?>> stats;
  final int periodCount;
  final List<(double, Color, String)> refLines;
  final bool showTemp;
  final _BoxStats? selected;
  final ValueChanged<_BoxStats> onTapBox;
  final double height;

  const _BoxChart({
    required this.days,
    required this.stats,
    required this.periodCount,
    required this.refLines,
    required this.showTemp,
    required this.selected,
    required this.onTapBox,
    this.height = 260,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, height);
        final geo = _Geometry(size, days.length, periodCount, stats, refLines);
        return GestureDetector(
          onTapDown: (details) {
            final hit = geo.hitTest(details.localPosition, stats);
            if (hit != null) onTapBox(hit);
          },
          child: CustomPaint(
            size: size,
            painter: _BoxPainter(
              days: days,
              stats: stats,
              refLines: refLines,
              showTemp: showTemp,
              selected: selected,
              geo: geo,
            ),
          ),
        );
      },
    );
  }
}

/// Shared layout math for painting and tap hit-testing.
class _Geometry {
  final Size size;
  final int dayCount;
  final int periodCount;
  late final double yMin;
  late final double yMax;

  static const leftPad = 34.0;
  static const rightPad = 34.0; // room for °C axis labels
  static const topPad = 10.0;
  static const bottomPad = 22.0;

  _Geometry(this.size, this.dayCount, this.periodCount,
      List<List<_BoxStats?>> stats, List<(double, Color, String)> refLines) {
    var lo = double.infinity;
    var hi = double.negativeInfinity;
    for (final row in stats) {
      for (final s in row) {
        if (s == null) continue;
        lo = math.min(lo, s.min);
        hi = math.max(hi, s.max);
      }
    }
    for (final (v, _, _) in refLines) {
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    if (!lo.isFinite) {
      lo = 60;
      hi = 160;
    }
    yMin = ((lo - 8) / 10).floor() * 10.0;
    yMax = ((hi + 8) / 10).ceil() * 10.0;
    if (yMax - yMin < 40) yMax = yMin + 40;
  }

  double get plotW => size.width - leftPad - rightPad;
  double get plotH => size.height - topPad - bottomPad;
  double get dayW => plotW / dayCount;
  double get boxW => math.min(24.0, dayW * 0.55);

  double y(double v) => topPad + (yMax - v) / (yMax - yMin) * plotH;

  /// Center x of the box for day [di]. All periods of a day overlap at
  /// the same x (semi-transparent), instead of sitting side by side.
  double boxCenterX(int di, int pi) => leftPad + di * dayW + dayW / 2;

  _BoxStats? hitTest(Offset pos, List<List<_BoxStats?>> stats) {
    _BoxStats? best;
    var bestDist = double.infinity;
    for (var di = 0; di < stats.length; di++) {
      for (var pi = 0; pi < stats[di].length; pi++) {
        final s = stats[di][pi];
        if (s == null) continue;
        final cx = boxCenterX(di, pi);
        final dx = (pos.dx - cx).abs();
        if (dx > dayW / 2 + 4) continue;
        final top = y(s.max);
        final bottom = y(s.min);
        final dy = pos.dy < top
            ? top - pos.dy
            : (pos.dy > bottom ? pos.dy - bottom : 0.0);
        final dist = dx + dy;
        if (dist < bestDist) {
          bestDist = dist;
          best = s;
        }
      }
    }
    // Only accept taps reasonably close to a box.
    return bestDist <= 40 ? best : null;
  }
}

class _BoxPainter extends CustomPainter {
  final List<DateTime> days;
  final List<List<_BoxStats?>> stats;
  final List<(double, Color, String)> refLines;
  final bool showTemp;
  final _BoxStats? selected;
  final _Geometry geo;

  _BoxPainter({
    required this.days,
    required this.stats,
    required this.refLines,
    required this.showTemp,
    required this.selected,
    required this.geo,
  });

  void _dashedLine(Canvas canvas, Offset a, Offset b, Paint paint,
      {double dash = 5.0, double gap = 4.0}) {
    final total = (b - a).distance;
    final dir = (b - a) / total;
    var drawn = 0.0;
    while (drawn < total) {
      final end = math.min(drawn + dash, total);
      canvas.drawLine(a + dir * drawn, a + dir * end, paint);
      drawn = end + gap;
    }
  }

  void _text(Canvas canvas, String text, Offset pos, TextStyle style,
      {bool alignRight = false, bool center = false}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    var x = pos.dx;
    if (alignRight) x -= tp.width;
    if (center) x -= tp.width / 2;
    tp.paint(canvas, Offset(x, pos.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final left = _Geometry.leftPad;
    final right = size.width - _Geometry.rightPad;
    const labelStyle = TextStyle(fontSize: 10, color: Color(0xFF9CA3AF));

    // Horizontal dashed gridlines every 10 mmHg + y labels.
    final gridPaint = Paint()
      ..color = const Color(0xFFE5E7EB)
      ..strokeWidth = 1;
    for (var v = geo.yMin; v <= geo.yMax; v += 10) {
      final yy = geo.y(v);
      _dashedLine(canvas, Offset(left, yy), Offset(right, yy), gridPaint);
      _text(canvas, v.toInt().toString(), Offset(left - 5, yy), labelStyle,
          alignRight: true);
    }

    // Reference lines (dashed, colored) with labels at right.
    for (final (v, color, label) in refLines) {
      if (v < geo.yMin || v > geo.yMax) continue;
      final yy = geo.y(v);
      _dashedLine(
        canvas,
        Offset(left, yy),
        Offset(right, yy),
        Paint()
          ..color = color.withValues(alpha: 0.75)
          ..strokeWidth = 1.2,
      );
      _text(canvas, label, Offset(right - 2, yy - 7),
          TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w600),
          alignRight: true);
    }

    // X labels (date), thinned when many days.
    final step = days.length <= 10 ? 1 : (days.length / 10).ceil();
    for (var di = 0; di < days.length; di += step) {
      final d = days[di];
      _text(
        canvas,
        '${d.month}/${d.day}',
        Offset(left + di * geo.dayW + geo.dayW / 2,
            size.height - _Geometry.bottomPad / 2),
        labelStyle,
        center: true,
      );
    }

    // Boxes.
    for (var di = 0; di < stats.length; di++) {
      for (var pi = 0; pi < stats[di].length; pi++) {
        final s = stats[di][pi];
        if (s == null) continue;
        final color = _periodColors[s.periodIndex % _periodColors.length];
        final cx = geo.boxCenterX(di, pi);
        final half = geo.boxW / 2;
        final isSel = selected != null &&
            selected!.day == s.day &&
            selected!.periodIndex == s.periodIndex;

        final whiskerPaint = Paint()
          ..color = color
          ..strokeWidth = isSel ? 1.4 : 1.0;
        // Whisker min-max with caps.
        canvas.drawLine(
            Offset(cx, geo.y(s.min)), Offset(cx, geo.y(s.max)), whiskerPaint);
        canvas.drawLine(Offset(cx - half * 0.7, geo.y(s.max)),
            Offset(cx + half * 0.7, geo.y(s.max)), whiskerPaint);
        canvas.drawLine(Offset(cx - half * 0.7, geo.y(s.min)),
            Offset(cx + half * 0.7, geo.y(s.min)), whiskerPaint);

        if (s.values.length == 1) {
          canvas.drawCircle(Offset(cx, geo.y(s.median)), 1.5,
              Paint()..color = color);
        } else {
          final rect = Rect.fromLTRB(
              cx - half, geo.y(s.q3), cx + half, geo.y(s.q1));
          canvas.drawRect(
              rect, Paint()..color = color.withValues(alpha: isSel ? 0.45 : 0.28));
          canvas.drawRect(
            rect,
            Paint()
              ..color = color.withValues(alpha: 0.85)
              ..style = PaintingStyle.stroke
              ..strokeWidth = isSel ? 1.4 : 1.0,
          );
          // Median line.
          canvas.drawLine(
            Offset(cx - half, geo.y(s.median)),
            Offset(cx + half, geo.y(s.median)),
            Paint()
              ..color = color
              ..strokeWidth = 1.4,
          );
        }
        if (isSel) {
          canvas.drawCircle(
              Offset(cx, geo.y(s.median)),
              2,
              Paint()..color = Colors.white);
          canvas.drawCircle(
              Offset(cx, geo.y(s.median)),
              2,
              Paint()
                ..color = color
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.6);
        }
      }
    }

    // Median line per period: thin solid line connecting box medians.
    final medianByPeriod = <int, List<Offset>>{};
    for (var di = 0; di < stats.length; di++) {
      for (var pi = 0; pi < stats[di].length; pi++) {
        final st = stats[di][pi];
        if (st == null) continue;
        medianByPeriod
            .putIfAbsent(st.periodIndex, () => [])
            .add(Offset(geo.boxCenterX(di, pi), geo.y(st.median)));
      }
    }
    for (final entry in medianByPeriod.entries) {
      final color = _periodColors[entry.key % _periodColors.length];
      final pts = entry.value;
      final paint = Paint()
        ..color = color.withValues(alpha: 0.9)
        ..strokeWidth = 0.8;
      for (var i = 1; i < pts.length; i++) {
        canvas.drawLine(pts[i - 1], pts[i], paint);
      }
    }

    // Temperature: one semi-transparent dashed line per period, in the
    // period's own color (right axis °C), so it reads apart from the boxes.
    final tempByPeriod = <int, List<(double, double)>>{};
    for (var di = 0; di < stats.length; di++) {
      for (var pi = 0; pi < stats[di].length; pi++) {
        final st = stats[di][pi];
        if (st == null || st.avgTemp == null) continue;
        tempByPeriod
            .putIfAbsent(st.periodIndex, () => [])
            .add((geo.boxCenterX(di, pi), st.avgTemp!));
      }
    }
    if (showTemp && tempByPeriod.isNotEmpty) {
      final allTemps = [
        for (final pts in tempByPeriod.values) ...pts.map((e) => e.$2)
      ];
      var tLo = (allTemps.reduce(math.min) - 2).floorToDouble();
      var tHi = (allTemps.reduce(math.max) + 2).ceilToDouble();
      if (tHi - tLo < 6) tHi = tLo + 6;
      double ty(double t) =>
          _Geometry.topPad + (tHi - t) / (tHi - tLo) * geo.plotH;
      for (final entry in tempByPeriod.entries) {
        final color =
            _periodColors[entry.key % _periodColors.length];
        final pts = entry.value;
        final linePaint = Paint()
          ..color = color.withValues(alpha: 0.35)
          ..strokeWidth = 1.0;
        for (var i = 1; i < pts.length; i++) {
          _dashedLine(canvas, Offset(pts[i - 1].$1, ty(pts[i - 1].$2)),
              Offset(pts[i].$1, ty(pts[i].$2)), linePaint,
              dash: 2.0, gap: 4.0);
        }
      }
      const tempLabelStyle =
          TextStyle(fontSize: 10, color: Color(0xFF64748B));
      _text(canvas, '${tHi.toInt()}°C',
          Offset(size.width - 2, _Geometry.topPad + 4), tempLabelStyle,
          alignRight: true);
      _text(canvas, '${tLo.toInt()}°C',
          Offset(size.width - 2, size.height - _Geometry.bottomPad - 4),
          tempLabelStyle,
          alignRight: true);
    }
  }

  @override
  bool shouldRepaint(covariant _BoxPainter old) =>
      old.stats != stats ||
      old.selected != selected ||
      old.showTemp != showTemp ||
      old.days != days ||
      old.geo.size != geo.size;
}

/// Compact recent-days box chart for the home screen: morning (6:00-9:00)
/// and afternoon (16:00-19:00) boxes overlapped per day plus median lines,
/// no temperature line.
class HomeTrendBoxChart extends StatelessWidget {
  final List<BloodPressureRecord> records;
  final bool systolic;
  final double height;
  final int days;

  const HomeTrendBoxChart({
    super.key,
    required this.records,
    required this.systolic,
    this.height = 150,
    this.days = 14,
  });

  static const _periods = [
    (0, 6 * 60, 9 * 60), // 早上, color index 0
    (2, 16 * 60, 19 * 60), // 下午, color index 2
  ];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final endDay = DateTime(now.year, now.month, now.day);
    final startDay = endDay.subtract(Duration(days: days - 1));
    final dayList = [
      for (var i = 0; i < days; i++) startDay.add(Duration(days: i))
    ];
    final buckets = List.generate(
        days, (_) => List.generate(_periods.length, (_) => <BloodPressureRecord>[]));
    for (final r in records) {
      final t = DateTime.fromMillisecondsSinceEpoch(r.measureTimeMs);
      final di = DateTime(t.year, t.month, t.day).difference(startDay).inDays;
      if (di < 0 || di >= days) continue;
      final minute = t.hour * 60 + t.minute;
      for (var slot = 0; slot < _periods.length; slot++) {
        final (_, start, end) = _periods[slot];
        if (minute >= start && minute < end) buckets[di][slot].add(r);
      }
    }
    final stats = List.generate(
        days,
        (di) => List.generate(_periods.length, (slot) {
              final recs = buckets[di][slot];
              if (recs.isEmpty) return null;
              final v = recs
                  .map((r) =>
                      (systolic ? r.systolic : r.diastolic).toDouble())
                  .toList()
                ..sort();
              return _BoxStats(dayList[di], _periods[slot].$1, v, recs);
            }));
    if (!stats.any((row) => row.any((s) => s != null))) {
      return SizedBox(
        height: height,
        child: Center(
            child: Text('近$days天早上/下午暂无记录',
                style: TextStyle(color: Colors.grey, fontSize: 12))),
      );
    }
    return SizedBox(
      height: height,
      child: _BoxChart(
        days: dayList,
        stats: stats,
        periodCount: _periods.length,
        refLines: systolic
            ? const [
                (120.0, Color(0xFFF59E0B), '120'),
                (140.0, Color(0xFFDC2626), '140'),
              ]
            : const [
                (80.0, Color(0xFFF59E0B), '80'),
                (90.0, Color(0xFFDC2626), '90'),
              ],
        showTemp: false,
        selected: null,
        onTapBox: (_) {},
        height: height,
      ),
    );
  }
}

/// Landscape fullscreen view of one chart, with the same filters
/// (date range, period visibility, temperature toggle) and tap detail.
class _FullscreenChartPage extends StatefulWidget {
  final String title;
  final bool isSystolic;
  final List<BloodPressureRecord> records;
  final List<_Period> periods;
  final DateTime startDay;
  final DateTime endDay;
  final bool showTemp;
  final List<(double, Color, String)> refLines;

  const _FullscreenChartPage({
    required this.title,
    required this.isSystolic,
    required this.records,
    required this.periods,
    required this.startDay,
    required this.endDay,
    required this.showTemp,
    required this.refLines,
  });

  @override
  State<_FullscreenChartPage> createState() => _FullscreenChartPageState();
}

class _FullscreenChartPageState extends State<_FullscreenChartPage> {
  late List<_Period> _periods;
  late DateTime _startDay;
  late DateTime _endDay;
  late bool _showTemp;
  _BoxStats? _selected;

  @override
  void initState() {
    super.initState();
    _periods = widget.periods;
    _startDay = widget.startDay;
    _endDay = widget.endDay;
    _showTemp = widget.showTemp;
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  List<DateTime> get _days {
    final days = <DateTime>[];
    var d = _startDay;
    while (!d.isAfter(_endDay)) {
      days.add(d);
      d = d.add(const Duration(days: 1));
    }
    return days;
  }

  List<int> get _visibleIndices => [
        for (var i = 0; i < _periods.length; i++)
          if (_periods[i].visible) i
      ];

  void _setRangeDays(int days) {
    final now = DateTime.now();
    setState(() {
      _endDay = DateTime(now.year, now.month, now.day);
      _startDay = _endDay.subtract(Duration(days: days - 1));
      _selected = null;
    });
  }

  Future<void> _pickRange() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: DateTimeRange(start: _startDay, end: _endDay),
      helpText: '选择起止日期',
    );
    if (picked == null) return;
    setState(() {
      _startDay =
          DateTime(picked.start.year, picked.start.month, picked.start.day);
      _endDay = DateTime(picked.end.year, picked.end.month, picked.end.day);
      _selected = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final stats = computeBoxStats(widget.records, _startDay, _days, _periods,
        _visibleIndices, widget.isSystolic);
    final hasData = stats.any((row) => row.any((s) => s != null));
    final totalDays = _endDay.difference(_startDay).inDays + 1;

    Widget miniChip(String label, bool selected, VoidCallback onTap,
        {Color? color}) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: selected
                ? (color ?? Colors.blue).withValues(alpha: 0.18)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: selected
                    ? (color ?? Colors.blue)
                    : Colors.grey[300]!),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 11,
                  color: selected ? Colors.black87 : Colors.grey)),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(
          children: [
            // Chart fills the whole landscape screen.
            Positioned.fill(
              child: !hasData
                  ? const Center(
                      child: Text('该范围内没有记录',
                          style: TextStyle(color: Colors.grey)))
                  : LayoutBuilder(
                      builder: (context, constraints) => _BoxChart(
                        days: _days,
                        stats: stats,
                        periodCount: _visibleIndices.length,
                        refLines: widget.refLines,
                        showTemp: _showTemp,
                        selected: _selected,
                        height: constraints.maxHeight,
                        onTapBox: (s) => setState(() => _selected = s),
                      ),
                    ),
            ),
            // Compact simplified labels overlaid inside the chart.
            Positioned(
              top: 6,
              left: 44,
              right: 6,
              child: Wrap(
                spacing: 5,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(widget.isSystolic ? '高压' : '低压',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700)),
                  for (final d in [7, 14, 30])
                    miniChip('$d天', totalDays == d, () => _setRangeDays(d)),
                  miniChip(
                      '${_startDay.month}/${_startDay.day}-${_endDay.month}/${_endDay.day}',
                      false,
                      _pickRange),
                  for (var i = 0; i < _periods.length; i++)
                    miniChip(
                      _periods[i].name,
                      _periods[i].visible,
                      () => setState(() {
                        _periods[i].visible = !_periods[i].visible;
                        _selected = null;
                      }),
                      color: _periodColors[i % _periodColors.length],
                    ),
                  miniChip('气温', _showTemp,
                      () => setState(() => _showTemp = !_showTemp)),
                  InkWell(
                    onTap: () => Navigator.pop(context),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(FontAwesomeIcons.xmark, size: 13),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: 44,
              bottom: 6,
              right: 40,
              child: Text(
                _selected == null
                    ? '点箱子看参数'
                    : _detailText(_selected!),
                style: const TextStyle(
                    fontSize: 11, color: Color(0xFF475569)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _detailText(_BoxStats s) {
    String n(double v) =>
        v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
    final period = _periods[s.periodIndex];
    return '${s.day.month}月${s.day.day}日 ${period.label}：'
        '最大 ${n(s.max)} · 最小 ${n(s.min)} · 中位数 ${n(s.median)} · '
        '平均 ${s.mean.toStringAsFixed(1)} · Q1 ${n(s.q1)} · Q3 ${n(s.q3)} · '
        '${s.values.length} 次'
        '${s.avgTemp != null ? ' · 平均气温 ${s.avgTemp!.toStringAsFixed(1)}°C' : ''}';
  }
}
