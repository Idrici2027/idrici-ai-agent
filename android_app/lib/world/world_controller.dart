import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'world_store.dart';

typedef WorldMindSink = Future<void> Function(String json);
typedef WorldLessonFetcher = Future<String?> Function(List<Map<String, dynamic>> needs);

/// خطوة مخبر/حوار على الخادم: ترجع Map الخادم أو ترمي عند فشل الاتصال.
typedef WorldServerCall = Future<Map<String, dynamic>> Function(Map<String, dynamic> request);
typedef WorldFileOpener = Future<bool> Function(String absolutePath);

enum WorldStatus { idle, loading, ready, error }

/// يملك WebView العالم الافتراضي. يُنشأ كسولاً عند أول دخول للعالم فقط،
/// فلا يكلّف فتح التطبيق ولا المحادثة ولا الميكروفون شيئاً.
///
/// كل فشل هنا يبقى محصوراً: يتحول إلى `status = error` مع رسالة، ويظل زر
/// «العودة إلى الواقع» يعمل. لا شيء يرمي إلى بقية التطبيق.
class WorldController {
  WorldController({
    WorldStore? store,
    this.onMind,
    this.onExpandChanged,
    this.lessonFetcher,
    this.labCall,
    this.dialogueCall,
    this.fileOpener,
  }) : _store = store ?? WorldStore();

  final WorldStore _store;
  WorldStore get store => _store;

  /// ينسخ ما يعيشه Nemo في العالم إلى عقله المحلي (انظر WorldBrainSink).
  final WorldMindSink? onMind;

  /// الصفحة طلبت تكبير/تصغير نافذة العالم (يملك Flutter التخطيط).
  final void Function(bool expanded)? onExpandChanged;

  /// يجلب دروس الجامعة من خادم Idrici (يرجع JSON أو null عند الفشل).
  final WorldLessonFetcher? lessonFetcher;

  /// مخبر الأبحاث والحوار (يتطلبان خادم Idrici). غيابهما = «بانتظار الخادم» في الواجهة، لا اختلاق.
  final WorldServerCall? labCall;
  final WorldServerCall? dialogueCall;
  final WorldFileOpener? fileOpener;

  bool expanded = false;
  bool _agentsOpen = false;
  bool _expandedBeforeAgents = false;
  bool _pendingOpenAgents = false;
  WebViewController? _web;
  Timer? _loadTimeout;
  bool _disposed = false;
  bool _pageLoaded = false;

  final ValueNotifier<WorldStatus> status =
      ValueNotifier<WorldStatus>(WorldStatus.idle);
  String errorText = '';

  WebViewController get web => _web!;
  bool get started => _web != null;

  /// يبدأ التحميل مرة واحدة؛ الاستدعاءات التالية تعيد التفعيل فقط.
  void activate() {
    if (_disposed) return;
    if (_web == null) {
      _start();
    } else {
      _run('window.world && window.world.setActive && window.world.setActive(true)');
    }
  }

  /// عند الخروج من العالم أو إيقاف التطبيق: يحفظ ويوقف حلقة الرسم.
  void deactivate() {
    if (_disposed || _web == null) return;
    _run('window.world && window.world.setActive && window.world.setActive(false)');
  }

  void _start() {
    status.value = WorldStatus.loading;
    final c = WebViewController();
    _web = c;
    c
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0xFF0F1722))
      ..addJavaScriptChannel('WorldBridge', onMessageReceived: (m) {
        unawaited(_onMessage(m.message));
      })
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) => unawaited(_onPageFinished()),
      ));
    _loadTimeout = Timer(const Duration(seconds: 20), () {
      if (status.value == WorldStatus.loading) _fail('timeout');
    });
    unawaited(c.loadFlutterAsset('assets/world/world.html'));
  }

  Future<void> _onPageFinished() async {
    if (_disposed || _pageLoaded) return;
    _pageLoaded = true;
    try {
      final payload = await _store.loadPayload();
      // jsonEncode يهرّب الحمولة كنص JS آمن.
      await _web!.runJavaScript('window.world && window.world.load(${jsonEncode(payload)})');
    } catch (e) {
      _fail('load:$e');
    }
  }

  Future<void> _onMessage(String msg) async {
    if (_disposed) return;
    if (msg == 'ready') {
      _loadTimeout?.cancel();
      status.value = WorldStatus.ready;
      if (_pendingOpenAgents) {
        _pendingOpenAgents = false;
        _run('window.world && window.world.openAgents && window.world.openAgents()');
      }
    } else if (msg.startsWith('save:')) {
      try {
        await _store.savePayload(msg.substring(5));
      } catch (_) {
        // الحفظ best-effort: لا يعطّل العالم ولا المحادثة.
      }
    } else if (msg.startsWith('mind:')) {
      try {
        await onMind?.call(msg.substring(5));
      } catch (_) {
        // نسخ الذكريات best-effort: لا يعطّل العالم ولا العقل.
      }
    } else if (msg == 'ui:expand') {
      _setExpanded(true, fromPage: true);
    } else if (msg == 'ui:collapse') {
      _setExpanded(false, fromPage: true);
    } else if (msg == 'ui:agents_open') {
      _agentsOpen = true;
      _expandedBeforeAgents = expanded;
      _setExpanded(true);
    } else if (msg == 'ui:agents_closed') {
      _agentsOpen = false;
      _setExpanded(_expandedBeforeAgents);
    } else if (msg == 'uni:sync') {
      unawaited(_syncUniversity());
    } else if (msg.startsWith('lab:')) {
      unawaited(_handleLab(msg.substring(4)));
    } else if (msg.startsWith('dlg:')) {
      unawaited(_handleDialogue(msg.substring(4)));
    } else if (msg.startsWith('libopen:')) {
      unawaited(_openLibraryFile(msg.substring(8)));
    } else if (msg.startsWith('error:')) {
      _fail(msg.substring(6));
    }
  }

  /// طلب مرحلة من مخبر الأبحاث: الخادم يكتب/يولّد، وهنا نحفظ الملفات ونتحقق منها
  /// (حجم + بصمة + ترويسة) قبل أن تُسجَّل في المكتبة. أي فشل يعود للصفحة بسببه الحقيقي.
  Future<void> _handleLab(String raw) async {
    Map<String, dynamic> req;
    try {
      req = (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return;
    }
    final reqId = '${req['reqId']}';
    Map<String, dynamic> out;
    final call = labCall;
    if (call == null) {
      out = {'reqId': reqId, 'ok': false, 'error': {'code': 'no_server', 'message': 'لا اتصال بخادم Idrici'}};
    } else {
      try {
        final res = await call(req).timeout(const Duration(seconds: 160));
        if (res['ok'] != true) {
          out = {'reqId': reqId, 'ok': false, 'error': res['error'] ?? {'code': 'server_error', 'message': ''}};
        } else {
          final data = Map<String, dynamic>.from((res['data'] as Map?) ?? const {});
          if (req['stage'] == 'produce') {
            final saved = await _saveProduct('${req['workId']}', data);
            if (saved == null) {
              out = {'reqId': reqId, 'ok': false, 'error': {'code': 'invalid_file', 'message': 'فشل حفظ الملف أو التحقق منه'}};
            } else {
              out = {'reqId': reqId, 'ok': true, 'origin': res['origin'], 'data': saved};
            }
          } else {
            out = {'reqId': reqId, 'ok': true, 'origin': res['origin'], 'data': data};
          }
        }
      } catch (e) {
        out = {'reqId': reqId, 'ok': false, 'error': {'code': 'no_connection', 'message': '$e'.length > 140 ? '$e'.substring(0, 140) : '$e'}};
      }
    }
    _run('window.world && window.world.labResult && window.world.labResult(${jsonEncode(jsonEncode(out))})');
  }

  Future<Map<String, dynamic>?> _saveProduct(String workId, Map<String, dynamic> data) async {
    final files = (data['files'] as List?)?.whereType<Map>().toList() ?? const [];
    if (files.isEmpty) return null;
    final saved = <Map<String, dynamic>>[];
    for (final f in files) {
      final bytes = base64Decode('${f['b64']}');
      final r = await _store.saveLibraryFile(workId, '${f['name']}', bytes);
      if (r['valid'] != true) return null;
      if (f['sha256'] != null && f['sha256'] != r['sha256']) return null;
      saved.add({...r, 'role': f['role'], 'pages': f['pages']});
    }
    final main = saved.firstWhere((f) => f['role'] == 'main', orElse: () => saved.first);
    return {
      'file': main,
      'files': saved.where((f) => f != main).toList(),
      'productState': data['productState'],
      'apk': data['apk'],
      'notes': data['notes'],
      'title': data['title'],
    };
  }

  Future<void> _handleDialogue(String raw) async {
    Map<String, dynamic> req;
    try {
      req = (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return;
    }
    final id = '${req['dialogueId']}';
    Map<String, dynamic> out;
    final call = dialogueCall;
    if (call == null) {
      out = {'dialogueId': id, 'ok': false, 'error': {'code': 'no_server'}};
    } else {
      try {
        final res = await call(req).timeout(const Duration(seconds: 60));
        out = {...res, 'dialogueId': id};
      } catch (e) {
        out = {'dialogueId': id, 'ok': false, 'error': {'code': 'no_connection'}};
      }
    }
    _run('window.world && window.world.dialogueResult && window.world.dialogueResult(${jsonEncode(jsonEncode(out))})');
  }

  Future<void> _openLibraryFile(String relative) async {
    String note;
    try {
      final abs = await _store.libraryAbsolutePath(relative);
      if (abs == null) {
        note = 'الملف غير موجود على هذا الجهاز.';
      } else if (fileOpener == null) {
        note = 'لا يوجد تطبيق لفتح الملف. المسار: $abs';
      } else {
        note = await fileOpener!(abs) ? 'فُتح الملف.' : 'لا يوجد تطبيق على الجهاز يفتح هذا النوع.';
      }
    } catch (e) {
      note = 'تعذّر فتح الملف.';
    }
    _run('window.world && window.world.notify && window.world.notify(${jsonEncode(note)})');
  }

  void _setExpanded(bool v, {bool fromPage = false}) {
    expanded = v;
    if (!fromPage) {
      _run('window.world && window.world.setExpanded && window.world.setExpanded(${v ? 'true' : 'false'})');
    }
    onExpandChanged?.call(v);
  }

  /// يفتح لوحة الوكلاء (يكبّر النافذة تلقائياً). إن لم يجهز العالم يُفتح عند جاهزيته.
  void openAgents() {
    if (_web == null) return;
    if (status.value == WorldStatus.ready) {
      _run('window.world && window.world.openAgents && window.world.openAgents()');
    } else {
      _pendingOpenAgents = true;
    }
  }

  /// يعيد النافذة إلى التخطيط الأصلي (يُستدعى عند العودة إلى الواقع).
  void resetExpanded() {
    if (_agentsOpen) _run('window.world && window.world.closeAgents && window.world.closeAgents()');
    _agentsOpen = false;
    if (expanded) _setExpanded(false);
  }

  Future<void> _syncUniversity() async {
    final fetch = lessonFetcher;
    final w = _web;
    if (fetch == null || w == null || _disposed) return;
    String note;
    try {
      final raw = await w.runJavaScriptReturningResult(
          'window.world && window.world.universityNeeds ? window.world.universityNeeds() : "[]"');
      var s = raw.toString();
      if (s.startsWith('"')) s = jsonDecode(s) as String;
      final needs = (jsonDecode(s) as List).cast<Map<String, dynamic>>();
      if (needs.isEmpty) {
        note = 'لا توجد مواد تنتظر دروساً الآن.';
      } else {
        final payload = await fetch(needs);
        if (payload == null) {
          note = 'تعذّر الاتصال بخادم Idrici. لم يُستورد شيء، وتبقى الدروس الحالية كما هي.';
        } else {
          final n = await w.runJavaScriptReturningResult(
              'window.world.importLessons(${jsonEncode(payload)})');
          note = 'اكتمل الجلب: دروس جديدة مستوردة = $n (علامة «مستورد — غير موثّق»).';
        }
      }
    } catch (e) {
      note = 'فشل جلب الدروس: $e';
    }
    _run('window.world && window.world.notify && window.world.notify(${jsonEncode(note)})');
  }

  void _fail(String why) {
    if (_disposed) return;
    _loadTimeout?.cancel();
    errorText = why;
    status.value = WorldStatus.error;
  }

  void _run(String js) {
    final w = _web;
    if (w == null || _disposed) return;
    unawaited(w.runJavaScript(js).catchError((_) {}));
  }

  // ---- ربط المحادثة: لا عقل منفصل. نظام المحادثة الحالي هو الذي يجيب.

  /// المستخدم أرسل رسالة: Nemo يتوقف ويستمع.
  void nemoCall() => _run('window.world && window.world.nemoCall && window.world.nemoCall()');

  /// وصل ردّ نظام المحادثة: يظهر فوق رأس Nemo ثم يعود لنشاطه.
  void nemoReply(String text) => _run(
      'window.world && window.world.nemoReply && window.world.nemoReply(${jsonEncode(text)})');

  /// فشل الطلب أو لم يأتِ ردّ: يعود Nemo لنشاطه (لا أثر إن كان الرد قد وصل).
  void nemoRelease() =>
      _run('window.world && window.world.nemoRelease && window.world.nemoRelease()');

  void dispose() {
    if (_disposed) return;
    _run('window.world && window.world.flush && window.world.flush()');
    _disposed = true;
    _loadTimeout?.cancel();
    status.dispose();
  }
}

/// واجهة العالم داخل منصّة المجسم. تعرض حالة التحميل/الخطأ فوق الصفحة.
class WorldView extends StatelessWidget {
  const WorldView({super.key, required this.controller});

  final WorldController controller;

  @override
  Widget build(BuildContext context) {
    if (!controller.started) return const SizedBox.shrink();
    return ValueListenableBuilder<WorldStatus>(
      valueListenable: controller.status,
      builder: (context, status, _) {
        return Stack(
          fit: StackFit.expand,
          children: [
            WebViewWidget(controller: controller.web),
            if (status == WorldStatus.error)
              ColoredBox(
                color: const Color(0xEE0F1722),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'تعذّر تشغيل العالم الافتراضي.\nالتطبيق الأصلي سليم — اضغط «العودة إلى الواقع».\n(${controller.errorText})',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Color(0xFFE9F1FB), fontSize: 13, height: 1.5),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
