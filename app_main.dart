import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

final FlutterLocalNotificationsPlugin notificationsPlugin =
    FlutterLocalNotificationsPlugin();
final FlutterTts flutterTts = FlutterTts();

Future<void> speakAnnouncement(String text) async {
  await flutterTts.setLanguage('en-IN');
  await flutterTts.setSpeechRate(0.45);
  await flutterTts.setVolume(1.0);
  await flutterTts.setPitch(1.0);
  await flutterTts.speak(text);
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  tz.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));

  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  const initSettings = InitializationSettings(android: androidInit);
  await notificationsPlugin.initialize(
    initSettings,
    onDidReceiveNotificationResponse: (NotificationResponse response) {
      if (response.payload != null && response.payload!.isNotEmpty) {
        speakAnnouncement(response.payload!);
      }
    },
  );

  final androidPlugin = notificationsPlugin
      .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
  await androidPlugin?.requestNotificationsPermission();
  await androidPlugin?.requestExactAlarmsPermission();

  runApp(const DavRoutineApp());
}

class DavRoutineApp extends StatelessWidget {
  const DavRoutineApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'DAV Palanga Routine',
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF1A3C6E),
        useMaterial3: true,
      ),
      home: const RoutineHomeScreen(),
    );
  }
}

class PeriodEntry {
  final int id;
  final int weekday;
  final int hour;
  final int minute;
  final String className;
  final String subject;

  PeriodEntry({
    required this.id,
    required this.weekday,
    required this.hour,
    required this.minute,
    required this.className,
    required this.subject,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'weekday': weekday,
        'hour': hour,
        'minute': minute,
        'className': className,
        'subject': subject,
      };

  factory PeriodEntry.fromJson(Map<String, dynamic> json) => PeriodEntry(
        id: json['id'],
        weekday: json['weekday'],
        hour: json['hour'],
        minute: json['minute'],
        className: json['className'],
        subject: json['subject'],
      );

  String get formattedTime {
    final h = hour > 12 ? hour - 12 : (hour == 0 ? 12 : hour);
    final amPm = hour >= 12 ? 'PM' : 'AM';
    final m = minute.toString().padLeft(2, '0');
    return '$h:$m $amPm';
  }
}

class RoutineHomeScreen extends StatefulWidget {
  const RoutineHomeScreen({super.key});

  @override
  State<RoutineHomeScreen> createState() => _RoutineHomeScreenState();
}

class _RoutineHomeScreenState extends State<RoutineHomeScreen> {
  String _teacherName = '';
  int _selectedDay = DateTime.now().weekday > 6 ? 1 : DateTime.now().weekday;
  List<PeriodEntry> _routine = [];
  bool _isScanning = false;

  final List<String> _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();
    final name = prefs.getString('teacher_name') ?? '';
    final savedList = prefs.getString('routine_data');

    setState(() {
      _teacherName = name;
      if (savedList != null) {
        final decoded = jsonDecode(savedList) as List;
        _routine = decoded.map((e) => PeriodEntry.fromJson(e)).toList();
      }
    });

    if (_teacherName.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _askTeacherName());
    }
  }

  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('teacher_name', _teacherName);
    await prefs.setString(
      'routine_data',
      jsonEncode(_routine.map((e) => e.toJson()).toList()),
    );
    await _rescheduleAllAlarms();
  }

  Future<void> _rescheduleAllAlarms() async {
    await notificationsPlugin.cancelAll();

    for (final entry in _routine) {
      int alarmHour = entry.hour;
      int alarmMinute = entry.minute - 2;
      if (alarmMinute < 0) {
        alarmMinute += 60;
        alarmHour = (alarmHour - 1) < 0 ? 23 : alarmHour - 1;
      }

      final scheduledDate =
          _nextInstanceOfDayAndTime(entry.weekday, alarmHour, alarmMinute);

      final androidDetails = AndroidNotificationDetails(
        'dav_class_alarm_channel_v2',
        'Class Bell Alarms',
        channelDescription: 'Alerts 2 minutes before each class',
        importance: Importance.max,
        priority: Priority.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: Int64List.fromList([0, 800, 400, 800, 400, 800]),
        fullScreenIntent: true,
        category: AndroidNotificationCategory.alarm,
        visibility: NotificationVisibility.public,
      );

      final voiceMessage =
          'Attention $_teacherName. Your next class is ${entry.className}, subject ${entry.subject}, in 2 minutes.';

      await notificationsPlugin.zonedSchedule(
        entry.id,
        'Class in 2 Mins: ${entry.className}',
        'Subject: ${entry.subject} at ${entry.formattedTime} • $_teacherName',
        scheduledDate,
        NotificationDetails(android: androidDetails),
        payload: voiceMessage,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
      );
    }
  }

  tz.TZDateTime _nextInstanceOfDayAndTime(int weekday, int hour, int minute) {
    final now = tz.TZDateTime.now(tz.local);
    tz.TZDateTime scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, hour, minute);

    while (scheduled.weekday != weekday || scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }
    return scheduled;
  }

  Future<void> _askTeacherName() async {
    final controller = TextEditingController(text: _teacherName);
    await showDialog(
      context: context,
      barrierDismissible: _teacherName.isNotEmpty,
      builder: (ctx) => AlertDialog(
        title: const Text('Teacher Setup'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Enter Teacher Name',
            hintText: 'e.g. Mr. R. K. Sharma',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () {
              if (controller.text.trim().isNotEmpty) {
                setState(() => _teacherName = controller.text.trim());
                _saveData();
                Navigator.pop(ctx);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _scanRoutinePhoto() async {
    final picker = ImagePicker();
    final image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;

    setState(() => _isScanning = true);
    try {
      final inputImage = InputImage.fromFilePath(image.path);
      final textRecognizer =
          TextRecognizer(script: TextRecognitionScript.latin);
      final recognizedText = await textRecognizer.processImage(inputImage);
      await textRecognizer.close();

      final timeRegex = RegExp(r'\b(\d{1,2})[:.](\d{2})\b');
      int addedCount = 0;

      for (final block in recognizedText.blocks) {
        for (final line in block.lines) {
          final match = timeRegex.firstMatch(line.text);
          if (match != null) {
            int hour = int.parse(match.group(1)!);
            int minute = int.parse(match.group(2)!);
            if (hour >= 1 && hour <= 6) hour += 12;

            final remainingText =
                line.text.replaceAll(match.group(0)!, '').trim();
            final newEntry = PeriodEntry(
              id: DateTime.now().millisecondsSinceEpoch % 100000 + addedCount,
              weekday: _selectedDay,
              hour: hour.clamp(0, 23),
              minute: minute.clamp(0, 59),
              className: remainingText.isNotEmpty ? remainingText : 'Check Class',
              subject: 'Tap to edit subject',
            );
            _routine.add(newEntry);
            addedCount++;
          }
        }
      }

      await _saveData();
      setState(() {});

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(addedCount > 0
                ? 'Detected $addedCount periods for ${_days[_selectedDay - 1]}. Tap any item to edit.'
                : 'No clear timings found in image. You can add manually.'),
          ),
        );
      }
    } finally {
      setState(() => _isScanning = false);
    }
  }

  Future<void> _openPeriodDialog({PeriodEntry? existing}) async {
    TimeOfDay selectedTime = existing != null
        ? TimeOfDay(hour: existing.hour, minute: existing.minute)
        : const TimeOfDay(hour: 8, minute: 30);
    final classCtrl = TextEditingController(text: existing?.className ?? '');
    final subjectCtrl = TextEditingController(text: existing?.subject ?? '');
    int day = existing?.weekday ?? _selectedDay;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'Add Class Period' : 'Edit Class Period'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  value: day,
                  decoration: const InputDecoration(labelText: 'Day'),
                  items: List.generate(
                    6,
                    (i) => DropdownMenuItem(value: i + 1, child: Text(_days[i])),
                  ),
                  onChanged: (v) => setDialogState(() => day = v ?? 1),
                ),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('Class Time: ${selectedTime.format(ctx)}'),
                  subtitle: const Text('Alarm will ring 2 minutes earlier'),
                  trailing: const Icon(Icons.access_time),
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: ctx,
                      initialTime: selectedTime,
                    );
                    if (picked != null) {
                      setDialogState(() => selectedTime = picked);
                    }
                  },
                ),
                TextField(
                  controller: classCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Class & Section (e.g. Class 6-A)',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: subjectCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Subject (e.g. Mathematics)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                if (classCtrl.text.trim().isEmpty ||
                    subjectCtrl.text.trim().isEmpty) return;

                final entry = PeriodEntry(
                  id: existing?.id ??
                      DateTime.now().millisecondsSinceEpoch % 100000,
                  weekday: day,
                  hour: selectedTime.hour,
                  minute: selectedTime.minute,
                  className: classCtrl.text.trim(),
                  subject: subjectCtrl.text.trim(),
                );

                setState(() {
                  if (existing != null) {
                    final idx = _routine.indexWhere((e) => e.id == existing.id);
                    if (idx != -1) _routine[idx] = entry;
                  } else {
                    _routine.add(entry);
                  }
                });
                _saveData();
                Navigator.pop(ctx);
              },
              child: const Text('Save & Set Alarm'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dayPeriods = _routine
        .where((e) => e.weekday == _selectedDay)
        .toList()
      ..sort((a, b) => (a.hour * 60 + a.minute).compareTo(b.hour * 60 + b.minute));

    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A3C6E),
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'D.A.V. Public School, Palanga, Patna',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            Text(
              _teacherName.isEmpty
                  ? 'Tap edit icon to set Teacher Name'
                  : 'Teacher: $_teacherName',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.volume_up),
            tooltip: 'Test Voice Announcement',
            onPressed: () {
              speakAnnouncement(
                'Attention ${_teacherName.isEmpty ? "Teacher" : _teacherName}. Your next class is Class 6 A, Mathematics, in 2 minutes.',
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.person_outline),
            tooltip: 'Edit Teacher Name',
            onPressed: _askTeacherName,
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: const Color(0xFFF0F4FA),
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: List.generate(6, (i) {
                final dayNum = i + 1;
                final isSelected = _selectedDay == dayNum;
                return ChoiceChip(
                  label: Text(_days[i]),
                  selected: isSelected,
                  onSelected: (_) => setState(() => _selectedDay = dayNum),
                );
              }),
            ),
          ),
          if (_isScanning) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _scanRoutinePhoto,
                    icon: const Icon(Icons.photo_camera_back),
                    label: const Text('Upload Routine Photo'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => _openPeriodDialog(),
                    icon: const Icon(Icons.add),
                    label: const Text('Add Period'),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: dayPeriods.isEmpty
                ? const Center(
                    child: Text(
                      'No classes scheduled for this day.\nUpload a routine photo or tap "Add Period".',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.builder(
                    itemCount: dayPeriods.length,
                    itemBuilder: (ctx, idx) {
                      final item = dayPeriods[idx];
                      return Card(
                        margin: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: const Color(0xFF1A3C6E),
                            foregroundColor: Colors.white,
                            child: Text('${idx + 1}'),
                          ),
                          title: Text(
                            '${item.className} • ${item.subject}',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            'Class: ${item.formattedTime}  |  Alarm: 2 mins before',
                          ),
                          onTap: () => _openPeriodDialog(existing: item),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: Colors.red),
                            onPressed: () {
                              setState(() => _routine.remove(item));
                              _saveData();
                            },
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
