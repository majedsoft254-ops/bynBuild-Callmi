import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:phone_state/phone_state.dart';

const green = Color(0xFF19A875);
const gold = Color(0xFFE0B65B);

Future<Directory> recordingsDir() async {
  final root = await getApplicationDocumentsDirectory();
  final dir = Directory('${root.path}/MAJED_SOFT_Recordings');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

void main() => runApp(const MajedApp());

class MajedApp extends StatefulWidget {
  const MajedApp({super.key});
  @override
  State<MajedApp> createState() => _MajedAppState();
}

class _MajedAppState extends State<MajedApp> {
  bool dark = true;
  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => dark = p.getBool('dark') ?? true);
    });
  }

  Future<void> setDark(bool value) async {
    setState(() => dark = value);
    final p = await SharedPreferences.getInstance();
    await p.setBool('dark', value);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'MAJED SOFT',
    theme: ThemeData(
      useMaterial3: true, brightness: dark ? Brightness.dark : Brightness.light,
      colorScheme: ColorScheme.fromSeed(seedColor: green, brightness: dark ? Brightness.dark : Brightness.light),
      scaffoldBackgroundColor: dark ? const Color(0xFF0D1513) : const Color(0xFFF4F7F5),
      appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF101D19), foregroundColor: Colors.white),
    ),
    home: HomePage(dark: dark, onTheme: setDark),
  );
}

class HomePage extends StatefulWidget {
  final bool dark;
  final ValueChanged<bool> onTheme;
  const HomePage({super.key, required this.dark, required this.onTheme});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final recorder = AudioRecorder();
  final player = AudioPlayer();
  List<FileSystemEntity> files = [];
  bool recording = false, busy = false, autoEnabled = false;
  bool recordingAutomatically = false;
  int tab = 0;
  String? currentPath, playing;
  Duration elapsed = Duration.zero;
  Timer? timer;
  StreamSubscription<PhoneState>? phoneSubscription;
  DateTime? started;

  @override
  void initState() {
    super.initState();
    refresh();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted && prefs.getBool('auto_record') == true) {
        _enableAutoRecording(showMessage: false);
      }
    });
  }
  @override
  void dispose() { phoneSubscription?.cancel(); timer?.cancel(); recorder.dispose(); player.dispose(); super.dispose(); }

  Future<void> _enableAutoRecording({bool showMessage = true}) async {
    final phone = await Permission.phone.request();
    if (!phone.isGranted) {
      if (mounted) _message('يلزم السماح بإذن حالة الهاتف لاكتشاف المكالمات.');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_record', false);
      if (mounted) setState(() => autoEnabled = false);
      return;
    }
    final mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      if (mounted) _message('يلزم السماح بالميكروفون للتسجيل التلقائي.');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_record', false);
      if (mounted) setState(() => autoEnabled = false);
      return;
    }
    await phoneSubscription?.cancel();
    if (mounted) setState(() => autoEnabled = true);
    phoneSubscription = PhoneState.stream.listen((event) async {
      if (!mounted || !autoEnabled) return;
      if (event.status == PhoneStateStatus.CALL_STARTED) {
        if (!recording && !busy) await startRecording(automatic: true);
      } else if (event.status == PhoneStateStatus.CALL_ENDED) {
        // لا نوقف التسجيل اليدوي عند انتهاء مكالمة؛ نوقف فقط التسجيل الذي بدأه الوضع التلقائي.
        if (recording && recordingAutomatically && !busy) {
          await stopRecording(automatic: true);
        }
      }
    }, onError: (error) {
      if (mounted) _message('تعذر متابعة حالة المكالمة: $error');
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_record', true);
    if (mounted) {
      setState(() => autoEnabled = true);
      if (showMessage) _message('تم تفعيل اكتشاف المكالمات والتسجيل التلقائي.');
    }
  }

  Future<void> _setAutoRecording(bool enabled) async {
    if (enabled) {
      await _enableAutoRecording();
    } else {
      await phoneSubscription?.cancel();
      phoneSubscription = null;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('auto_record', false);
      if (mounted) {
        setState(() => autoEnabled = false);
        _message('تم إيقاف التسجيل التلقائي.');
      }
    }
  }

  Future<void> refresh() async {
    final d = await recordingsDir();
    final list = d.listSync().whereType<File>().toList()
      ..sort((a,b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    if (mounted) setState(() => files = list);
  }

  Future<void> startRecording({bool automatic = false}) async {
    if (busy || recording) return;
    setState(() => busy = true);
    try {
      final status = await Permission.microphone.request();
      if (!status.isGranted) {
        if (status.isPermanentlyDenied) await openAppSettings();
        throw Exception('يلزم السماح باستخدام الميكروفون لبدء التسجيل.');
      }
      if (!await recorder.hasPermission()) throw Exception('تعذر الوصول إلى الميكروفون.');
      final dir = await recordingsDir();
      final stamp = DateTime.now().toIso8601String().replaceAll(':','-').split('.').first;
      final path = '${dir.path}/MAJED_$stamp.m4a';
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 128000, sampleRate: 44100), path: path);
      currentPath = path;
      recordingAutomatically = automatic;
      started = DateTime.now();
      timer?.cancel();
      timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (started != null && mounted) setState(() => elapsed = DateTime.now().difference(started!));
      });
      setState(() => recording = true);
    } catch (e) {
      if (mounted) _message(e.toString().replaceFirst('Exception: ', ''));
    } finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> stopRecording({bool automatic = false}) async {
    if (!recording || busy) return;
    setState(() => busy = true);
    try {
      await recorder.stop();
      timer?.cancel(); timer = null; started = null;
      setState(() {
        recording = false;
        recordingAutomatically = false;
        currentPath = null;
        elapsed = Duration.zero;
      });
      await refresh();
      if (mounted) _message(automatic ? 'انتهت المكالمة وتم حفظ التسجيل تلقائيًا.' : 'تم حفظ التسجيل داخل مجلد MAJED_SOFT_Recordings.');
    } catch (e) { if (mounted) _message('تعذر إيقاف التسجيل: $e'); }
    finally { if (mounted) setState(() => busy = false); }
  }

  Future<void> playFile(File file) async {
    try {
      if (playing == file.path) {
        await player.stop(); setState(() => playing = null);
      } else {
        await player.stop();
        await player.play(DeviceFileSource(file.path));
        setState(() => playing = file.path);
        player.onPlayerComplete.listen((_) { if (mounted) setState(() => playing = null); });
      }
    } catch (e) { _message('تعذر تشغيل الملف: $e'); }
  }

  Future<void> deleteFile(File file) async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: const Text('حذف التسجيل؟'), content: Text(file.uri.pathSegments.last),
      actions: [TextButton(onPressed: () => Navigator.pop(c,false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(c,true), child: const Text('حذف'))]));
    if (ok == true) { await file.delete(); await refresh(); }
  }

  void _message(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  String durationText(Duration d) => '${d.inHours.toString().padLeft(2,'0')}:${(d.inMinutes%60).toString().padLeft(2,'0')}:${(d.inSeconds%60).toString().padLeft(2,'0')}';

  @override
  Widget build(BuildContext context) {
    final pages = [_home(), _recordings(), _settings(), _supportPage()];
    return Directionality(textDirection: TextDirection.rtl, child: Scaffold(
      appBar: AppBar(
        title: const Row(children: [Icon(Icons.graphic_eq, color: gold), SizedBox(width: 9), Text('MAJED SOFT', style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1))]),
        actions: [PopupMenuButton<int>(onSelected: (v) => setState(() => tab = v),
          itemBuilder: (_) => const [PopupMenuItem(value: 0, child: Text('الرئيسية')), PopupMenuItem(value: 1, child: Text('التسجيلات')), PopupMenuItem(value: 2, child: Text('الإعدادات')), PopupMenuItem(value: 3, child: Text('الدعم الفني'))])],
      ),
      body: Stack(fit: StackFit.expand, children: [
        Image.asset('assets/brand/majed_soft_background.jpg', fit: BoxFit.cover),
        ColoredBox(color: Colors.black.withValues(alpha: widget.dark ? .76 : .86)),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Keep content readable on phones and tablets; on wide screens
              // it stays centered instead of stretching edge-to-edge.
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: SizedBox(
                    width: double.infinity,
                    child: pages[tab],
                  ),
                ),
              );
            },
          ),
        ),
      ]),
      bottomNavigationBar: NavigationBar(
        height: 68,
        labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
        selectedIndex: tab, onDestinationSelected: (v) => setState(() => tab = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'الرئيسية'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'التسجيلات'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'الإعدادات'),
          NavigationDestination(icon: Icon(Icons.support_agent_outlined), selectedIcon: Icon(Icons.support_agent), label: 'الدعم'),
        ]),
    ));
  }

  Widget _home() => LayoutBuilder(builder: (context, constraints) {
    final pad = constraints.maxWidth < 360 ? 12.0 : 18.0;
    return ListView(padding: EdgeInsets.all(pad), children: [
    Container(padding: const EdgeInsets.all(22), decoration: BoxDecoration(
      gradient: const LinearGradient(colors: [Color(0xFF173D30), Color(0xFF10231D)]),
      borderRadius: BorderRadius.circular(22), border: Border.all(color: gold.withValues(alpha:.45))),
      child: Column(children: [
        const Icon(Icons.call, size: 42, color: gold),
        const SizedBox(height: 12),
        const Text('مسجل الصوت', style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold, color: Colors.white)),
        const SizedBox(height: 8),
        const Text('تسجيل صوت الميكروفون مع محاولة الاكتشاف التلقائي للمكالمات', textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
        const SizedBox(height: 24),
        Text(durationText(elapsed), style: const TextStyle(fontSize: 32, color: gold, fontWeight: FontWeight.bold)),
        const SizedBox(height: 20),
        SizedBox(width: 190, height: 56, child: FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: recording ? Colors.red.shade700 : green, foregroundColor: Colors.white),
          onPressed: busy ? null : (recording ? stopRecording : startRecording),
          icon: Icon(recording ? Icons.stop : Icons.fiber_manual_record),
          label: Text(busy ? 'يرجى الانتظار...' : recording ? 'إيقاف التسجيل' : 'بدء التسجيل'),
        )),
      ])),
    const SizedBox(height: 18),
    _notice(),
    const SizedBox(height: 18),
    _sectionTitle('أحدث التسجيلات', onTap: () => setState(() => tab = 1)),
    if (files.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Text('لا توجد تسجيلات حتى الآن')))
    else ...files.take(3).map((e) => _fileTile(e as File)),
  ]);
  });

  Widget _notice() => Container(padding: const EdgeInsets.all(14), decoration: BoxDecoration(
    color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(14)),
    child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(Icons.info_outline, color: gold), SizedBox(width: 10),
      Expanded(child: Text('تنبيه: يكتشف التطبيق المكالمات ويحاول تسجيل الميكروفون تلقائيًا عندما تكون عملية التطبيق نشطة وتسمح قيود أندرويد بذلك. لا يضمن النظام تسجيل صوت الطرف الآخر أو استمرار التسجيل عند إغلاق التطبيق. استخدم التسجيل بموافقة الأطراف ووفق القوانين المحلية.')),
    ]));

  Widget _recordings() => LayoutBuilder(builder: (context, constraints) {
    final pad = constraints.maxWidth < 360 ? 8.0 : 14.0;
    return RefreshIndicator(onRefresh: refresh, child: files.isEmpty
      ? ListView(children: const [SizedBox(height: 150), Center(child: Icon(Icons.folder_open, size: 55)), Center(child: Text('لا توجد تسجيلات محفوظة'))])
      : ListView(padding: EdgeInsets.all(pad), children: [
        _sectionTitle('كل التسجيلات (${files.length})'),
        ...files.map((e) => _fileTile(e as File))
      ]));
  });

  Widget _sectionTitle(String title, {VoidCallback? onTap}) => Row(children: [
    Expanded(child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
    if (onTap != null) TextButton(onPressed: onTap, child: const Text('عرض الكل'))
  ]);

  Widget _fileTile(File file) {
    final name = file.uri.pathSegments.last;
    final date = file.lastModifiedSync();
    return Card(child: ListTile(
      leading: const CircleAvatar(backgroundColor: Color(0xFF173D30), child: Icon(Icons.audio_file, color: gold)),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${date.year}/${date.month}/${date.day}  ${date.hour.toString().padLeft(2,'0')}:${date.minute.toString().padLeft(2,'0')}'),
      trailing: Wrap(spacing: 0, children: [
        IconButton(tooltip: 'تشغيل أو إيقاف', onPressed: () => playFile(file), icon: Icon(playing == file.path ? Icons.stop_circle : Icons.play_circle, color: green)),
        IconButton(tooltip: 'حذف', onPressed: () => deleteFile(file), icon: const Icon(Icons.delete_outline, color: Colors.redAccent)),
      ]),
    ));
  }

  Widget _supportPage() => LayoutBuilder(builder: (context, constraints) {
    final pad = constraints.maxWidth < 360 ? 12.0 : 18.0;
    final bannerHeight = constraints.maxHeight < 520 ? 210.0 : 280.0;
    return ListView(padding: EdgeInsets.all(pad), children: [
    ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Stack(alignment: Alignment.bottomCenter, children: [
        Image.asset('assets/brand/majed_soft_background.jpg', height: bannerHeight, width: double.infinity, fit: BoxFit.cover),
        Container(
          width: double.infinity, padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black.withValues(alpha: .88)])),
          child: const Column(children: [
            Text('MAJED SOFT', style: TextStyle(fontSize: 25, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 1.2)),
            SizedBox(height: 6),
            Text('فريق الدعم الفني', style: TextStyle(fontSize: 19, color: Colors.white, fontWeight: FontWeight.bold)),
            Text('معًا نحو التميز', style: TextStyle(color: Colors.white70)),
          ]),
        ),
      ]),
    ),
    const SizedBox(height: 18),
    Card(color: Theme.of(context).colorScheme.surface.withValues(alpha: .92), child: const ListTile(
      leading: CircleAvatar(backgroundColor: Color(0xFF0B5C9E), child: Icon(Icons.support_agent, color: Colors.white)),
      title: Text('الدعم الفني MAJED SOFT'),
      subtitle: Text('تواصل مع المطور ماجدبرهوت للحصول على المساعدة.'),
    )),
    const SizedBox(height: 12),
    Card(color: Theme.of(context).colorScheme.surface.withValues(alpha: .92), child: ListTile(
      leading: const Icon(Icons.chat, color: Color(0xFF25D366), size: 30),
      title: const Text('التواصل عبر واتساب'),
      subtitle: const Text('967783857897'),
      trailing: const Icon(Icons.open_in_new),
      onTap: _support,
    )),
    const SizedBox(height: 10),
    const Center(child: Text('MAJED SOFT • تطوير: ماجدبرهوت', style: TextStyle(color: Colors.white70))),
  ]);
  });

  Widget _settings() => LayoutBuilder(builder: (context, constraints) {
    final pad = constraints.maxWidth < 360 ? 12.0 : 18.0;
    return ListView(padding: EdgeInsets.all(pad), children: [
 => ListView(padding: const EdgeInsets.all(18), children: [
    const Text('الإعدادات', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
    const SizedBox(height: 12),
    Card(child: SwitchListTile(
      secondary: const Icon(Icons.call, color: green),
      title: const Text('التسجيل التلقائي للمكالمات'),
      subtitle: const Text('يحاول بدء تسجيل الميكروفون عند اكتشاف المكالمة وإيقافه عند انتهائها. يتطلب بقاء التطبيق نشطًا وقد تمنعه قيود النظام.'),
      value: autoEnabled, onChanged: busy ? null : _setAutoRecording)),
    Card(child: SwitchListTile(
      secondary: const Icon(Icons.dark_mode_outlined, color: gold),
      title: const Text('الوضع الداكن'), subtitle: const Text('تغيير مظهر التطبيق'),
      value: widget.dark, onChanged: widget.onTheme)),
    Card(child: ListTile(
      leading: const Icon(Icons.folder, color: green), title: const Text('مجلد حفظ التسجيلات'),
      subtitle: const Text('تخزين التطبيق: MAJED_SOFT_Recordings'),
      onTap: () => _message('مسار الحفظ: ${(recordingsDirSyncHint)}'))),
    Card(child: ListTile(
      leading: const Icon(Icons.support_agent, color: gold), title: const Text('الدعم الفني'),
      subtitle: const Text('تواصل مع المطور ماجدبرهوت'),
      trailing: const Icon(Icons.open_in_new),
      onTap: () => setState(() => tab = 3))),
    const SizedBox(height: 24),
    const Center(child: Text('MAJED SOFT', style: TextStyle(color: gold, fontWeight: FontWeight.bold, fontSize: 20))),
    const Center(child: Text('تطوير: ماجدبرهوت')),
    const Center(child: Text('الإصدار 1.0.0')),
  ]);
  });

  String get recordingsDirSyncHint => 'داخل مساحة ملفات التطبيق';
  Future<void> _support() async {
    const uri = 'https://wa.me/967783857897?text=مرحباً%20فريق%20MAJED%20SOFT';
    // WhatsApp URL is opened by the platform through a browser intent.
    final url = Uri.parse(uri);
    if (await canLaunchUrl(url)) { await launchUrl(url, mode: LaunchMode.externalApplication); }
    else { _message('تعذر فتح واتساب. رقم الدعم: 967783857897'); }
  }
}
