import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const AttendanceApp());

class AttendanceApp extends StatelessWidget {
  const AttendanceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'بصمة الدوام',
      locale: const Locale('ar'),
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'Roboto',
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF16866A)),
        scaffoldBackgroundColor: const Color(0xFFF5F8F7),
      ),
      home: const AttendanceHome(),
    );
  }
}

class AttendanceRecord {
  AttendanceRecord({required this.date, required this.checkIn, this.checkOut});
  final String date;
  final DateTime checkIn;
  DateTime? checkOut;

  Map<String, dynamic> toJson() => {
    'date': date, 'checkIn': checkIn.toIso8601String(),
    'checkOut': checkOut?.toIso8601String(),
  };

  factory AttendanceRecord.fromJson(Map<String, dynamic> json) =>
      AttendanceRecord(
        date: json['date'] as String,
        checkIn: DateTime.parse(json['checkIn'] as String),
        checkOut: json['checkOut'] == null
            ? null : DateTime.parse(json['checkOut'] as String),
      );
}

class AttendanceHome extends StatefulWidget {
  const AttendanceHome({super.key});
  @override
  State<AttendanceHome> createState() => _AttendanceHomeState();
}

class _AttendanceHomeState extends State<AttendanceHome> {
  final LocalAuthentication _auth = LocalAuthentication();
  List<AttendanceRecord> _records = [];
  bool _loading = true;
  bool _busy = false;
  int _workMinutes = 8 * 60;
  String _startTime = '09:00';
  double _monthlySalary = 0;

  AttendanceRecord? get _openRecord {
    for (final r in _records.reversed) {
      if (r.checkOut == null) return r;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('records') ?? '[]';
    try {
      _records = (jsonDecode(raw) as List)
          .map((e) => AttendanceRecord.fromJson(Map<String, dynamic>.from(e)))
          .toList()
        ..sort((a, b) => b.checkIn.compareTo(a.checkIn));
    } catch (_) {
      _records = [];
    }
    _workMinutes = p.getInt('workMinutes') ?? 480;
    _startTime = p.getString('startTime') ?? '09:00';
    _monthlySalary = p.getDouble('monthlySalary') ?? 0;
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('records', jsonEncode(_records.map((e) => e.toJson()).toList()));
    await p.setInt('workMinutes', _workMinutes);
    await p.setString('startTime', _startTime);
    await p.setDouble('monthlySalary', _monthlySalary);
  }

  Future<bool> _verifyBiometric() async {
    try {
      final supported = await _auth.isDeviceSupported();
      final canCheck = await _auth.canCheckBiometrics;
      if (!supported || !canCheck) {
        _message('الهاتف لا يدعم التحقق بالبصمة أو لم يتم إعدادها. فعّل بصمة الهاتف من الإعدادات أولاً.');
        return false;
      }
      return await _auth.authenticate(
        localizedReason: 'أكد هويتك لتسجيل الحضور أو الانصراف',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
    } catch (e) {
      _message('تعذر تشغيل البصمة. تأكد من إعدادها في الهاتف.');
      return false;
    }
  }

  Future<void> _punch() async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await _verifyBiometric();
    if (ok && mounted) {
      final now = DateTime.now();
      final open = _openRecord;
      if (open == null) {
        final key = _dateKey(now);
        final existing = _records.where((r) => r.date == key).toList();
        if (existing.isNotEmpty) {
          _message('تم تسجيل حضور اليوم بالفعل وإغلاقه. لا يمكن بدء فترة ثانية في اليوم نفسه.');
        } else {
          _records.insert(0, AttendanceRecord(date: key, checkIn: now));
          await _save();
          _message('تم تسجيل الحضور بنجاح');
        }
      } else {
        open.checkOut = now;
        await _save();
        _message('تم تسجيل الانصراف بنجاح');
      }
      if (mounted) setState(() {});
    }
    if (mounted) setState(() => _busy = false);
  }

  String _dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _date(DateTime d) => '${d.day}/${d.month}/${d.year}';
  String _time(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String _duration(int mins) {
    final h = mins ~/ 60, m = mins % 60;
    return '${h}س ${m}د';
  }

  int _worked(AttendanceRecord r) {
    final end = r.checkOut ?? DateTime.now();
    final diff = end.difference(r.checkIn).inMinutes;
    return diff < 0 ? 0 : diff;
  }

  int get _todayMinutes {
    final key = _dateKey(DateTime.now());
    return _records.where((r) => r.date == key).fold(0, (s, r) => s + _worked(r));
  }

  int get _monthMinutes {
    final now = DateTime.now();
    return _records.where((r) => r.checkIn.year == now.year && r.checkIn.month == now.month)
        .fold(0, (s, r) => s + _worked(r));
  }

  int get _overtimeMinutes => _records
      .where((r) => r.checkOut != null)
      .fold(0, (s, r) => s + (_worked(r) > _workMinutes ? _worked(r) - _workMinutes : 0));

  int get _lateMinutes {
    final parts = _startTime.split(':');
    final start = int.parse(parts[0]) * 60 + int.parse(parts[1]);
    return _records.where((r) => r.checkOut != null).fold(0, (s, r) {
      final actual = r.checkIn.hour * 60 + r.checkIn.minute;
      return s + (actual > start ? actual - start : 0);
    });
  }

  void _message(String value) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value), behavior: SnackBarBehavior.floating));
  }

  Future<void> _settings() async {
    final salary = TextEditingController(text: _monthlySalary == 0 ? '' : _monthlySalary.toStringAsFixed(0));
    TimeOfDay start = TimeOfDay(
      hour: int.parse(_startTime.split(':')[0]),
      minute: int.parse(_startTime.split(':')[1]),
    );
    int duration = _workMinutes;
    await showModalBottomSheet(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) => Padding(
        padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('إعدادات الدوام', style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
          const SizedBox(height: 18),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('موعد بداية العمل'),
            subtitle: Text(start.format(ctx)),
            trailing: const Icon(Icons.schedule),
            onTap: () async {
              final picked = await showTimePicker(context: ctx, initialTime: start);
              if (picked != null) setSheet(() => start = picked);
            },
          ),
          const SizedBox(height: 8),
          Text('عدد ساعات العمل اليومية: ${duration ~/ 60} ساعة و${duration % 60} دقيقة'),
          Slider(
            value: duration.toDouble(), min: 60, max: 720, divisions: 44,
            label: '${duration ~/ 60} ساعة',
            onChanged: (v) => setSheet(() => duration = v.round()),
          ),
          TextField(
            controller: salary, keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'الراتب الشهري (اختياري)', suffixText: 'جنيه', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 18),
          FilledButton(
            onPressed: () async {
              _startTime = '${start.hour.toString().padLeft(2, '0')}:${start.minute.toString().padLeft(2, '0')}';
              _workMinutes = duration;
              _monthlySalary = double.tryParse(salary.text) ?? 0;
              await _save();
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) setState(() {});
            },
            child: const Text('حفظ الإعدادات'),
          ),
        ]),
      )),
    );
    salary.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final open = _openRecord;
    return Scaffold(
      appBar: AppBar(
        title: const Text('بصمتي', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [IconButton(onPressed: _settings, icon: const Icon(Icons.settings_outlined), tooltip: 'الإعدادات')],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xFF117A62), Color(0xFF22A884)]),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(children: [
                      const Icon(Icons.fingerprint, color: Colors.white, size: 54),
                      const SizedBox(height: 8),
                      Text(_date(DateTime.now()), style: const TextStyle(color: Colors.white70)),
                      const SizedBox(height: 6),
                      Text(_time(DateTime.now()), style: const TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Text(open == null ? 'لم يتم تسجيل الحضور بعد' : 'تم تسجيل الحضور ${_time(open.checkIn)}',
                        style: const TextStyle(color: Colors.white, fontSize: 15)),
                      const SizedBox(height: 18),
                      SizedBox(width: double.infinity, height: 52,
                        child: ElevatedButton.icon(
                          onPressed: _busy ? null : _punch,
                          icon: _busy
                              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : Icon(open == null ? Icons.login : Icons.logout),
                          label: Text(_busy ? 'جارٍ التحقق...' : open == null ? 'تسجيل الحضور بالبصمة' : 'تسجيل الانصراف بالبصمة',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                          style: ElevatedButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF117A62)),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 18),
                  Row(children: [
                    Expanded(child: _statCard('ساعات اليوم', _duration(_todayMinutes), Icons.today_outlined)),
                    const SizedBox(width: 10),
                    Expanded(child: _statCard('ساعات الشهر', _duration(_monthMinutes), Icons.calendar_month_outlined)),
                  ]),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _statCard('إضافي الشهر', _duration(_overtimeMinutes), Icons.more_time)),
                    const SizedBox(width: 10),
                    Expanded(child: _statCard('تأخير الشهر', _duration(_lateMinutes), Icons.alarm_off_outlined)),
                  ]),
                  const SizedBox(height: 22),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    const Text('سجل الحضور والانصراف', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
                    Text('${_records.length} يوم', style: TextStyle(color: Colors.grey.shade600)),
                  ]),
                  const SizedBox(height: 8),
                  if (_records.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
                      child: const Column(children: [
                        Icon(Icons.event_note_outlined, size: 38, color: Colors.grey),
                        SizedBox(height: 8), Text('لا توجد سجلات حتى الآن'),
                        Text('اضغط تسجيل الحضور لبدء يوم العمل', style: TextStyle(color: Colors.grey)),
                      ]),
                    )
                  else
                    ..._records.map((r) => Card(
                      elevation: 0, margin: const EdgeInsets.only(bottom: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      child: ListTile(
                        leading: CircleAvatar(backgroundColor: const Color(0xFFE3F3EE), child: const Icon(Icons.fingerprint, color: Color(0xFF16866A))),
                        title: Text(_date(r.checkIn), style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text('حضور: ${_time(r.checkIn)}   •   انصراف: ${r.checkOut == null ? 'لم يسجل' : _time(r.checkOut!)}'),
                        trailing: Text(_duration(_worked(r)), style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF16866A))),
                      ),
                    )),
                  const SizedBox(height: 12),
                  Text('بداية الدوام: $_startTime  •  المطلوب يوميًا: ${_duration(_workMinutes)}',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                  if (_monthlySalary > 0)
                    Text('الراتب الشهري المسجل: ${_monthlySalary.toStringAsFixed(0)} جنيه',
                      textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                ],
              ),
            ),
    );
  }

  Widget _statCard(String title, String value, IconData icon) => Container(
    padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: const Color(0xFF16866A)),
      const SizedBox(height: 9),
      Text(value, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      Text(title, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
    ]),
  );
}
