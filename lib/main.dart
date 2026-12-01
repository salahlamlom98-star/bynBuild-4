import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AttendanceApp());
}

const List<String> _gregorianMonthsAr = [
  'يناير',
  'فبراير',
  'مارس',
  'أبريل',
  'مايو',
  'يونيو',
  'يوليو',
  'أغسطس',
  'سبتمبر',
  'أكتوبر',
  'نوفمبر',
  'ديسمبر',
];

class AttendanceEntry {
  final String id;
  final DateTime checkIn;
  final DateTime? checkOut;
  final String authMethod;

  const AttendanceEntry({
    required this.id,
    required this.checkIn,
    required this.checkOut,
    required this.authMethod,
  });

  bool get isOpen => checkOut == null;

  Duration get workedDuration {
    final end = checkOut ?? DateTime.now();
    if (end.isBefore(checkIn)) return Duration.zero;
    return end.difference(checkIn);
  }

  AttendanceEntry copyWith({
    DateTime? checkOut,
    String? authMethod,
  }) {
    return AttendanceEntry(
      id: id,
      checkIn: checkIn,
      checkOut: checkOut ?? this.checkOut,
      authMethod: authMethod ?? this.authMethod,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'checkIn': checkIn.toIso8601String(),
        'checkOut': checkOut?.toIso8601String(),
        'authMethod': authMethod,
      };

  factory AttendanceEntry.fromJson(Map<String, dynamic> json) {
    return AttendanceEntry(
      id: json['id'] as String,
      checkIn: DateTime.parse(json['checkIn'] as String),
      checkOut: json['checkOut'] != null ? DateTime.parse(json['checkOut'] as String) : null,
      authMethod: json['authMethod'] as String? ?? 'بصمة الهاتف',
    );
  }
}

class AttendanceController extends ChangeNotifier {
  static const _kEntriesKey = 'att_entries_v1';
  static const _kTargetHoursKey = 'att_target_hours_v1';

  final LocalAuthentication _auth = LocalAuthentication();

  bool isLoading = true;
  bool isAuthenticating = false;
  String? activeActionType;
  double dailyTargetHours = 8.0;
  int selectedYear = DateTime.now().year;
  int selectedMonth = DateTime.now().month;
  String? statusMessage;
  List<AttendanceEntry> entries = [];

  Future<void> init() async {
    isLoading = true;
    statusMessage = null;
    notifyListeners();
    try {
      final now = DateTime.now();
      selectedYear = now.year;
      selectedMonth = now.month;

      final prefs = await SharedPreferences.getInstance();
      dailyTargetHours = prefs.getDouble(_kTargetHoursKey) ?? 8.0;
      final raw = prefs.getString(_kEntriesKey);
      if (raw != null && raw.isNotEmpty) {
        final list = jsonDecode(raw) as List;
        entries = list.map((e) => AttendanceEntry.fromJson(e as Map<String, dynamic>)).toList();
      }
    } catch (_) {
      statusMessage = 'تعذر تحميل السجلات المحفوظة على الجهاز.';
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  void selectGregorianMonth(int year, int month) {
    final normalized = DateTime(year, month, 1);
    selectedYear = normalized.year;
    selectedMonth = normalized.month;
    notifyListeners();
  }

  void jumpToCurrentGregorianMonth() {
    final now = DateTime.now();
    selectedYear = now.year;
    selectedMonth = now.month;
    notifyListeners();
  }

  AttendanceEntry? get activeEntry {
    for (final e in entries) {
      if (e.isOpen) return e;
    }
    return null;
  }

  List<AttendanceEntry> get selectedMonthEntries {
    return entries
        .where((e) => e.checkIn.year == selectedYear && e.checkIn.month == selectedMonth)
        .toList();
  }

  int get workedDaysInSelectedMonth {
    final days = <String>{};
    for (final e in selectedMonthEntries) {
      days.add('${e.checkIn.year}-${e.checkIn.month}-${e.checkIn.day}');
    }
    return days.length;
  }

  Duration get todayTotalDuration {
    final now = DateTime.now();
    Duration total = Duration.zero;
    for (final e in entries) {
      if (_isSameDay(e.checkIn, now)) {
        total += e.workedDuration;
      }
    }
    return total;
  }

  Duration get selectedMonthTotalDuration {
    Duration total = Duration.zero;
    for (final e in selectedMonthEntries) {
      total += e.workedDuration;
    }
    return total;
  }

  static bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  Future<void> setDailyTargetHours(double hours) async {
    if (hours < 1 || hours > 24) return;
    dailyTargetHours = hours;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kTargetHoursKey, hours);
    notifyListeners();
  }

  Future<String?> punchCheckIn() async {
    if (isAuthenticating) return null;
    if (activeEntry != null) {
      return 'يوجد تسجيل حضور مفتوح بالفعل. اضغط على زر بصمة الانصراف أولًا.';
    }
    return _runBiometricPunch(isCheckOut: false);
  }

  Future<String?> punchCheckOut() async {
    if (isAuthenticating) return null;
    if (activeEntry == null) {
      return 'لا يوجد تسجيل حضور مفتوح. اضغط على زر بصمة الحضور أولًا.';
    }
    return _runBiometricPunch(isCheckOut: true);
  }

  Future<String?> _runBiometricPunch({required bool isCheckOut}) async {
    isAuthenticating = true;
    activeActionType = isCheckOut ? 'out' : 'in';
    statusMessage = null;
    notifyListeners();

    try {
      final canCheck = await _auth.canCheckBiometrics;
      final isSupported = await _auth.isDeviceSupported();
      if (!canCheck && !isSupported) {
        return 'الجهاز لا يدعم البصمة أو قفل الشاشة البيومتري.';
      }

      final biometrics = await _auth.getAvailableBiometrics();
      final authenticated = await _auth.authenticate(
        localizedReason: isCheckOut
            ? 'يرجى تأكيد بصمتك لتسجيل الانصراف'
            : 'يرجى تأكيد بصمتك لتسجيل الحضور',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
          useErrorDialogs: true,
        ),
      );

      if (!authenticated) {
        return 'تم إلغاء التحقق بالبصمة أو لم يتطابق.';
      }

      final methodLabel = biometrics.contains(BiometricType.fingerprint)
          ? 'بصمة الإصبع'
          : 'قفل الهاتف البيومتري';

      final now = DateTime.now();
      if (!isCheckOut) {
        final newEntry = AttendanceEntry(
          id: 'att_${now.millisecondsSinceEpoch}',
          checkIn: now,
          checkOut: null,
          authMethod: methodLabel,
        );
        entries = [newEntry, ...entries];
        selectedYear = now.year;
        selectedMonth = now.month;
        await _persist();
        return 'تم تسجيل الحضور بنجاح.';
      } else {
        final open = activeEntry!;
        entries = entries.map((e) {
          if (e.id != open.id) return e;
          return e.copyWith(checkOut: now);
        }).toList();
        await _persist();
        return 'تم تسجيل الانصراف وحساب ساعات العمل.';
      }
    } on PlatformException catch (e) {
      if (e.code == 'NotAvailable' || e.code == 'NotEnrolled') {
        return 'لا توجد بصمة مسجلة على الهاتف. فعّل البصمة من إعدادات الأمان أولًا.';
      }
      if (e.code == 'LockedOut' || e.code == 'PermanentlyLockedOut') {
        return 'تم قفل البصمة مؤقتًا لكثرة المحاولات. حاول لاحقًا.';
      }
      return 'تعذر التحقق عبر البصمة (${e.message ?? e.code}).';
    } catch (_) {
      return 'حدث خطأ أثناء التحقق البيومتري.';
    } finally {
      isAuthenticating = false;
      activeActionType = null;
      notifyListeners();
    }
  }

  Future<void> deleteEntry(String id) async {
    entries = entries.where((e) => e.id != id).toList();
    await _persist();
    notifyListeners();
  }

  Future<void> clearAll() async {
    entries = [];
    await _persist();
    notifyListeners();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kEntriesKey, jsonEncode(entries.map((e) => e.toJson()).toList()));
  }
}

String formatDuration(Duration d) {
  final totalSeconds = d.inSeconds.abs();
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final h = hours.toString().padLeft(2, '0');
  final m = minutes.toString().padLeft(2, '0');
  final s = seconds.toString().padLeft(2, '0');
  return '$h:$m:$s';
}

String formatTime(DateTime dt) {
  final h = dt.hour.toString().padLeft(2, '0');
  final m = dt.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

String formatGregorianDate(DateTime dt) {
  final d = dt.day.toString().padLeft(2, '0');
  final monthName = _gregorianMonthsAr[dt.month - 1];
  return '$d $monthName ${dt.year}م';
}

String formatGregorianMonthLabel(int year, int month) {
  return '${_gregorianMonthsAr[month - 1]} $yearم';
}

class AttendanceApp extends StatefulWidget {
  const AttendanceApp({super.key});

  @override
  State<AttendanceApp> createState() => _AttendanceAppState();
}

class _AttendanceAppState extends State<AttendanceApp> {
  final AttendanceController _controller = AttendanceController();

  @override
  void initState() {
    super.initState();
    _controller.init();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'بصمة الدوام',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1D4ED8),
          brightness: Brightness.light,
        ),
        fontFamily: 'Roboto',
      ),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: AttendanceHomePage(controller: _controller),
    );
  }
}

class AttendanceHomePage extends StatefulWidget {
  final AttendanceController controller;
  const AttendanceHomePage({super.key, required this.controller});

  @override
  State<AttendanceHomePage> createState() => _AttendanceHomePageState();
}

class _AttendanceHomePageState extends State<AttendanceHomePage> {
  Future<void> _onCheckIn() async {
    final msg = await widget.controller.punchCheckIn();
    if (!mounted || msg == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _onCheckOut() async {
    final msg = await widget.controller.punchCheckOut();
    if (!mounted || msg == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _editTargetDialog() async {
    final ctrl = TextEditingController(text: widget.controller.dailyTargetHours.toStringAsFixed(0));
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ساعات الدوام اليومية المطلوبة'),
        content: TextField(
          controller: ctrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'عدد الساعات (مثال: 8)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () async {
              final val = double.tryParse(ctrl.text.trim());
              if (val != null && val >= 1 && val <= 24) {
                await widget.controller.setDailyTargetHours(val);
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        if (c.isLoading) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }

        final active = c.activeEntry;
        final isCheckedIn = active != null;
        final todayDur = c.todayTotalDuration;
        final monthDur = c.selectedMonthTotalDuration;
        final monthEntries = c.selectedMonthEntries;
        final daysInMonth = DateTime(c.selectedYear, c.selectedMonth + 1, 0).day;
        final now = DateTime.now();
        final isCurrentMonth = c.selectedYear == now.year && c.selectedMonth == now.month;
        final canCheckIn = !c.isAuthenticating && !isCheckedIn;
        final canCheckOut = !c.isAuthenticating && isCheckedIn;

        return Scaffold(
          appBar: AppBar(
            title: const Text('بصمة الحضور والانصراف'),
            actions: [
              IconButton(
                icon: const Icon(Icons.tune),
                tooltip: 'تعديل ساعات الدوام اليومية',
                onPressed: _editTargetDialog,
              ),
              if (c.entries.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.delete_sweep_outlined),
                  tooltip: 'مسح السجل',
                  onPressed: () async {
                    await c.clearAll();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('تم مسح سجل الحضور والانصراف.')),
                    );
                  },
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              if (c.statusMessage != null)
                Card(
                  color: Theme.of(context).colorScheme.errorContainer,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(c.statusMessage!),
                  ),
                ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            isCheckedIn ? Icons.verified_user : Icons.fingerprint,
                            color: isCheckedIn ? Colors.green.shade700 : Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            isCheckedIn
                                ? 'مسجل حضور منذ ${formatTime(active.checkIn)}'
                                : 'غير مسجل حضور حاليًا',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 54,
                              child: FilledButton.icon(
                                onPressed: canCheckIn ? _onCheckIn : null,
                                icon: (c.isAuthenticating && c.activeActionType == 'in')
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.fingerprint),
                                label: const Text('بصمة حضور'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: SizedBox(
                              height: 54,
                              child: FilledButton.tonalIcon(
                                onPressed: canCheckOut ? _onCheckOut : null,
                                icon: (c.isAuthenticating && c.activeActionType == 'out')
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.fingerprint),
                                label: const Text('بصمة انصراف'),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.chevron_right),
                        tooltip: 'الشهر الميلادي السابق',
                        onPressed: () => c.selectGregorianMonth(c.selectedYear, c.selectedMonth - 1),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: isCurrentMonth ? null : c.jumpToCurrentGregorianMonth,
                          child: Column(
                            children: [
                              Text(
                                formatGregorianMonthLabel(c.selectedYear, c.selectedMonth),
                                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                              ),
                              Text(
                                isCurrentMonth ? 'الشهر الميلادي الحالي ($daysInMonth يوم)' : 'اضغط للعودة للشهر الحالي',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.chevron_left),
                        tooltip: 'الشهر الميلادي التالي',
                        onPressed: () => c.selectGregorianMonth(c.selectedYear, c.selectedMonth + 1),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('ساعات الشهر الميلادي'),
                            const SizedBox(height: 4),
                            Text(
                              formatDuration(monthDur),
                              style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'أيام الدوام: ${c.workedDaysInSelectedMonth} من $daysInMonth يوم',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('ساعات اليوم'),
                            const SizedBox(height: 4),
                            Text(
                              formatDuration(todayDur),
                              style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'المعدل اليومي: ${c.dailyTargetHours.toStringAsFixed(0)} س',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'سجل ${formatGregorianMonthLabel(c.selectedYear, c.selectedMonth)}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              if (monthEntries.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: Text('لا توجد بصمات مسجلة في هذا الشهر الميلادي.')),
                  ),
                )
              else
                ...monthEntries.map((e) {
                  final outText = e.checkOut != null ? formatTime(e.checkOut!) : 'مستمر';
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: Icon(e.isOpen ? Icons.timelapse : Icons.fact_check),
                      title: Text('${formatGregorianDate(e.checkIn)} • حضور ${formatTime(e.checkIn)} ← انصراف $outText'),
                      subtitle: Text('المدة المحسوبة: ${formatDuration(e.workedDuration)} • ${e.authMethod}'),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => c.deleteEntry(e.id),
                      ),
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }
}
