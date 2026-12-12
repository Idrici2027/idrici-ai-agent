import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'world_server_link.dart';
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
    this.serverLink,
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

  /// الخادم الدائم (ساعة/رواتب/مهام/مكتبة). غيابه = لا مزامنة، والعالم يعمل محلياً كما كان.
  final WorldServerLink? serverLink;

  bool expanded = false;
  bool _agentsOpen = false;
  bool _expandedBeforeAgents = false;
  bool _pendingOpenAgents = false;
  WebViewController? _web;
  Timer? _loadTimeout;
  bool _disposed = false;
  bool _pageLoaded = false;
  Timer? _syncTimer;
  bool _syncing = false;
  DateTime? _lastSync;
  double _libSince = 0; // أحدث created_at حقيقي رأيناه من المكتبة الخادمية (يُعاد ضبطه كل جلسة: جلب كامل مرة واحدة)
  static const Duration _syncEvery = Duration(seconds: 45);

  /// مفتاح عام ثابت لواجهة العالم: عند تكبير النافذة/تصغيرها تنتقل WorldView بين موضعين في شجرة الودجات؛
  /// بدون GlobalKey كان Flutter يهدم الـWebView ويبنيه من جديد فيضيع حدث «ظاهر» وتتجمّد الساعة حتى
  /// يخرج المستخدم إلى المحادثة ويعود. معه تُنقل نفس الواجهة (نفس العالم) من موضع إلى آخر.
  final GlobalKey viewKey = GlobalKey(debugLabel: 'world_webview');
  final List<Timer> _resumeKicks = <Timer>[];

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
      _startServerSync();
      _kickResume();
    }
  }

  /// يطلب من الصفحة التأكد أن حلقة العالم تعمل (يعيد تشغيلها إن كانت متوقفة، ولا يضاعفها إن كانت تعمل).
  /// آمن للتكرار. يُستدعى بعد أي إعادة تركيب للـWebView (تكبير/تصغير النافذة، فتح لوحة، عودة من الخلفية).
  void ensureRunning() {
    _run('window.world && window.world.ensureRunning && window.world.ensureRunning()');
  }

  /// سلسلة قصيرة من طلبات الاستئناف بعد التركيب (الإطار التالي ثم 250ms ثم 1s ثم 3s)؛ تُلغى القديمة أولاً فلا تتراكم.
  void _kickResume() {
    if (_disposed) return;
    _cancelResumeKicks();
    for (final ms in const [0, 250, 1000, 3000]) {
      _resumeKicks.add(Timer(Duration(milliseconds: ms), ensureRunning));
    }
  }

  void _cancelResumeKicks() {
    for (final t in _resumeKicks) {
      t.cancel();
    }
    _resumeKicks.clear();
  }

  /// عند الخروج من العالم أو إيقاف التطبيق: يحفظ ويوقف حلقة الرسم.
  void deactivate() {
    if (_disposed || _web == null) return;
    _cancelResumeKicks();
    _stopServerSync(); // لا مؤقت شبكة والعالم مغلق (بطارية/بيانات)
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
      _startServerSync();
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
    } else if (msg == 'srv:sync' || msg == 'srv:sync:force') {
      unawaited(_syncServer(force: msg.endsWith(':force')));
    } else if (msg.startsWith('cul:')) {
      unawaited(_culture(msg.substring(4)));
    } else if (msg.startsWith('srvctl:')) {
      unawaited(_serverControl(msg.substring(7)));
    } else if (msg.startsWith('srvstart:')) {
      unawaited(_serverStart(msg.substring(9)));
    } else if (msg.startsWith('srvfile:')) {
      unawaited(_serverDownload(msg.substring(8)));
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

  // ---------------------------------------------------------------- الخادم الدائم

  void _startServerSync() {
    if (serverLink == null || _disposed || _syncTimer != null) return;
    if (status.value != WorldStatus.ready) return;
    unawaited(_syncServer());
    _syncTimer = Timer.periodic(_syncEvery, (_) => unawaited(_syncServer()));
  }

  void _stopServerSync() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  void _serverNote(String text) =>
      _run('window.world && window.world.serverNote && window.world.serverNote(${jsonEncode(text)})');

  /// ينفّذ سطر JS يعيد JSON نصاً (يعالج التغليف بعلامات اقتباس في Android) ويرجع Map أو null.
  Future<Map<String, dynamic>?> _jsJson(String js) async {
    final w = _web;
    if (w == null || _disposed) return null;
    try {
      final raw = await w.runJavaScriptReturningResult(js);
      var s = raw.toString();
      if (s.startsWith('"')) s = jsonDecode(s) as String;
      final d = jsonDecode(s);
      return d is Map ? d.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  /// جلب حالة الخادم الدائم وتمريرها كما هي إلى الصفحة (الدمج والتحقق في world_lab.js). فشل الشبكة يُبلَّغ بصدق
  /// (ok:false + رمز) فلا يُدّعى أن شيئاً تزامن. بعد الدمج: يُرفع إلى الخادم ما أنجزه الهاتف محلياً ولم يصل (عملان كحد أقصى لكل دورة).
  Future<void> _syncServer({bool force = false}) async {
    final link = serverLink;
    if (link == null || _web == null || _disposed || _syncing) return;
    if (status.value != WorldStatus.ready) return;
    final now = DateTime.now();
    if (!force && _lastSync != null && now.difference(_lastSync!) < const Duration(seconds: 15)) return;
    _syncing = true;
    _lastSync = now;
    try {
      // كل خدمة مستقلة: فشل المكتبة لا يمحو تحديث الرواتب أو المهام، والعكس.
      // حالة الساعة وحدها تحدد اتصال الخادم؛ أما نتائج الخدمات الأخرى فتُدمج فقط عند نجاحها.
      Map<String, dynamic>? st, sal, jobs, lib;
      final errors = <String, String>{};
      Future<Map<String, dynamic>?> attempt(
          String name, Future<Map<String, dynamic>> Function() call) async {
        try {
          final value = await call().timeout(const Duration(seconds: 25));
          if (value['ok'] == false) {
            errors[name] = '${value['error'] ?? 'server_error'}';
            return null;
          }
          return value;
        } catch (e) {
          final msg = '$e';
          errors[name] = msg.length > 140 ? msg.substring(0, 140) : msg;
          return null;
        }
      }

      st = await attempt('state', link.state);
      sal = await attempt('salaries', link.salaries);
      jobs = await attempt('jobs', link.jobs);
      final simPayload = await _fetchSim(link, st);
      lib = await attempt('library', () => link.library(_libSince));
      final products = (lib?['products'] as List?) ?? const [];
      double maxCreated = _libSince;
      for (final item in products) {
        if (item is Map && item['createdAt'] is num) {
          final created = (item['createdAt'] as num).toDouble();
          if (created > maxCreated) maxCreated = created;
        }
      }
      final payload = <String, dynamic>{
        'ok': st != null,
        'at': now.millisecondsSinceEpoch,
        if (st != null) 'state': st,
        'salariesOk': sal != null,
        if (sal != null) 'salaries': (sal['salaries'] as List?) ?? const [],
        'jobsOk': jobs != null,
        if (jobs != null) 'jobs': (jobs['jobs'] as List?) ?? const [],
        'libraryOk': lib != null,
        if (lib != null) 'products': products,
        if (errors.isNotEmpty)
          'partialErrors': errors.map((k, v) => MapEntry(k, v)),
        if (st == null)
          'error': {
            'code': 'state_unavailable',
            'message': errors['state'] ?? 'تعذر قراءة حالة الخادم'
          },
      };
      if (_disposed) return;
      // محاكاة العالم الخادمية تُمرَّر قبل بقية الدمج؛ فشلها لا يمنع الرواتب والمكتبة (يُعلَّم stale صراحة).
      final simRes = await _jsJson(
          'window.world && window.world.simSync ? window.world.simSync(${jsonEncode(jsonEncode(simPayload))}) : "{}"');
      if (simRes != null && simRes['ok'] == true && simRes['cursor'] is num) {
        _simCursor = (simRes['cursor'] as num).toInt();
      }
      final res = await _jsJson(
          'window.world && window.world.serverSync ? window.world.serverSync(${jsonEncode(jsonEncode(payload))}) : "{}"');
      if (res == null || res['ok'] != true) return;
      // تقدّم مؤشر المكتبة فقط بعد أن دمجتها الصفحة فعلاً (هامش ثانية: الدمج مكرِّر الأمان).
      if (maxCreated > _libSince) _libSince = maxCreated > 1 ? maxCreated - 1 : 0;
      final ups = (res['uploads'] as List?)?.whereType<Map>().toList() ?? const [];
      for (final u in ups) {
        if (_disposed) return;
        await _uploadWork(link, u.cast<String, dynamic>());
      }
    } finally {
      _syncing = false;
    }
  }

  int _simCursor = 0;

  /// لقطة المحاكاة + أحداثها منذ آخر cursor (حتى 3 صفحات). عند أي فشل: ok=false فتعلّم الصفحة الحالة stale.
  Future<Map<String, dynamic>> _fetchSim(
      WorldServerLink link, Map<String, dynamic>? state) async {
    final snapFn = link.simSnapshot, evFn = link.simEvents;
    if (snapFn == null || evFn == null || state == null) {
      return {'ok': false, 'error': {'code': 'sim_unavailable'}};
    }
    try {
      final snap = await snapFn().timeout(const Duration(seconds: 20));
      if (snap['ok'] != true) return {'ok': false, 'error': snap['error'] ?? {'code': 'sim_error'}};
      final events = <dynamic>[];
      var since = _simCursor;
      final latest = (snap['cursor'] as num?)?.toInt() ?? 0;
      if (latest < since) since = 0; // الخادم أُعيد بناؤه: نبدأ من جديد
      for (var page = 0; page < 3; page++) {
        final ev = await evFn(since).timeout(const Duration(seconds: 20));
        if (ev['ok'] != true) break;
        events.addAll((ev['events'] as List?) ?? const []);
        since = (ev['cursor'] as num?)?.toInt() ?? since;
        if (ev['more'] != true) break;
      }
      final health = state['health'];
      return {
        'ok': true,
        'snapshot': snap,
        'events': events,
        if (health is Map) 'health': health,
        'stale': health is Map && health['state'] == 'down',
      };
    } catch (e) {
      return {'ok': false, 'error': {'code': 'sim_fetch_failed', 'message': '$e'.substring(0, '$e'.length > 140 ? 140 : '$e'.length)}};
    }
  }

  static final RegExp _cultureAgent = RegExp(r'^[a-z]{2,12}$');

  /// أوامر دار الثقافة من الصفحة: status | sources:<id> | search:<id> | project:<id>. التحقق من المعرّف هنا ثم على الخادم.
  Future<void> _culture(String cmd) async {
    final link = serverLink;
    if (link == null || _web == null || _disposed) return;
    final parts = cmd.split(':');
    final kind = parts.first;
    final id = parts.length > 1 ? parts[1] : null;
    if (id != null && !_cultureAgent.hasMatch(id)) return;
    Future<void> send(Map<String, dynamic> r) async {
      if (_disposed) return;
      await _jsJson(
          'window.world && window.world.cultureResult ? window.world.cultureResult(${jsonEncode(jsonEncode(r))}) : "{}"');
    }

    Map<String, dynamic> fail(String type, Object e) => {
          'type': type,
          'agentId': id,
          'ok': false,
          'error': {'code': 'request_failed', 'message': '$e'.length > 160 ? '$e'.substring(0, 160) : '$e'},
        };
    Map<String, dynamic> wrap(String type, Map<String, dynamic> v) => v['ok'] == false
        ? {'type': type, 'agentId': id, 'ok': false, 'error': v['error'] ?? {'code': 'server_error'}}
        : {'type': type, 'agentId': id, 'ok': true, 'data': v};
    try {
      switch (kind) {
        case 'status':
          {
            final f = link.cultureStatus;
            if (f != null) await send(wrap('status', await f()));
            break;
          }
        case 'sources':
          {
            final f = link.cultureSources;
            if (f != null && id != null) await send(wrap('sources', await f(id)));
            break;
          }
        case 'search':
          {
            final f = link.cultureSearch;
            if (f != null && id != null) {
              await send(wrap('search', await f(id)));
              final s = link.cultureStatus;
              if (s != null) await send(wrap('status', await s()));
            }
            break;
          }
        case 'project':
          {
            final f = link.cultureProject;
            if (f != null && id != null) {
              await send(wrap('project', await f(id)));
              unawaited(_syncServer(force: true));
            }
            break;
          }
      }
    } catch (e) {
      await send(fail(kind, e));
    }
  }

  /// يرفع عملاً محلياً منجزاً إلى المكتبة الدائمة بعد إعادة فحص بصمة كل ملف على القرص.
  /// الخادم يعيد الفحص ويمنع التكرار (workId+version)؛ ما يُرفض نهائياً لا يُعاد إرساله.
  Future<void> _uploadWork(WorldServerLink link, Map<String, dynamic> d) async {
    final workId = '${d['workId']}';
    Map<String, dynamic> out;
    try {
      final files = <Map<String, dynamic>>[];
      String? bad;
      for (final f in (d['files'] as List? ?? const []).whereType<Map>()) {
        final path = '${f['path']}';
        final bytes = await _store.readLibraryBytes(path);
        if (bytes == null) {
          bad = 'local_missing';
          break;
        }
        final sum = sha256.convert(bytes).toString();
        if (sum != '${f['sha256']}') {
          bad = 'local_mismatch';
          break;
        }
        files.add({
          'name': path.substring(path.lastIndexOf('/') + 1),
          'ext': '${f['ext']}'.toLowerCase(),
          'role': f['role'],
          'pages': f['pages'],
          'sha256': sum,
          'b64': base64Encode(bytes),
        });
      }
      if (bad != null || files.isEmpty) {
        out = {'workId': workId, 'ok': false, 'error': {'code': bad ?? 'local_missing'}};
      } else {
        final res = await link.upload({
          'agentId': d['agentId'],
          'workId': workId,
          'title': d['title'],
          'description': d['description'],
          'summary': d['summary'],
          'version': d['version'],
          'kind': d['kind'],
          'kindAr': d['kindAr'],
          'productState': d['productState'],
          'sources': d['sources'] ?? const [],
          'extendsId': d['extendsId'],
          'files': files,
        });
        out = res['ok'] == true
            ? {'workId': workId, 'ok': true, 'productId': res['id'], 'duplicate': res['duplicate'] == true}
            : {'workId': workId, 'ok': false, 'error': res['error'] ?? {'code': 'upload_failed'}};
      }
    } catch (e) {
      out = {'workId': workId, 'ok': false, 'error': {'code': 'no_connection'}};
    }
    if (_disposed) return;
    _run('window.world && window.world.serverUploadResult && window.world.serverUploadResult(${jsonEncode(jsonEncode(out))})');
  }

  String _serverErrorAr(Object? error) {
    final code = error is Map ? '${error['code']}' : '$error';
    switch (code) {
      case 'job_conflict':
        return 'للوكيل مشروع نشط على الخادم أو أن المفتاح استُخدم لطلب مختلف.';
      case 'bad_action':
        return 'هذا الإجراء غير ممكن لحالة المهمة الحالية.';
      case 'job_not_found':
        return 'المهمة غير موجودة على الخادم.';
      case 'no_connection':
        return 'تعذّر الاتصال بالخادم.';
      default:
        return 'رفض الخادم الطلب ($code).';
    }
  }

  Future<void> _serverControl(String raw) async {
    final link = serverLink;
    if (link == null) {
      _serverNote('لا اتصال بالخادم الدائم.');
      return;
    }
    try {
      final r = (jsonDecode(raw) as Map).cast<String, dynamic>();
      final res = await link.jobAction('${r['jobId']}', '${r['action']}');
      _serverNote(res['ok'] == true ? 'نُفّذ الأمر على الخادم.' : _serverErrorAr(res['error']));
    } catch (e) {
      _serverNote('تعذّر تنفيذ الأمر على الخادم.');
    }
    unawaited(_syncServer(force: true));
  }

  Future<void> _serverStart(String raw) async {
    final link = serverLink;
    if (link == null) {
      _serverNote('لا اتصال بالخادم الدائم.');
      return;
    }
    try {
      final r = (jsonDecode(raw) as Map).cast<String, dynamic>();
      final res = await link.startJob('${r['agentId']}', '${r['key']}');
      if (res['ok'] == true) {
        _serverNote(res['duplicate'] == true
            ? 'المشروع موجود على الخادم من قبل (لم يُنشأ مشروع ثانٍ).'
            : 'بدأ المشروع على الخادم، وسيتقدّم بتحريك العامل/cron حتى والتطبيق مغلق.');
      } else {
        _serverNote(_serverErrorAr(res['error']));
      }
    } catch (e) {
      _serverNote('تعذّر بدء المشروع على الخادم.');
    }
    unawaited(_syncServer(force: true));
  }

  /// ينزّل ملف منتج خادمي، يتحقق من بصمته (المتوقعة من البيانات الوصفية + ما أعلنه الخادم) ومن ترويسته،
  /// ثم يحفظه محلياً. لا يُسجَّل في الصفحة ولا يُفتح شيء إلا بعد نجاح كل الفحوص.
  Future<void> _serverDownload(String raw) async {
    final link = serverLink;
    Map<String, dynamic> out;
    String productId = '', name = '';
    try {
      final r = (jsonDecode(raw) as Map).cast<String, dynamic>();
      productId = '${r['productId']}';
      name = '${r['name']}';
      final expected = '${r['sha256']}'.toLowerCase();
      final ext = '${r['ext']}';
      if (link == null) {
        out = {'ok': false, 'productId': productId, 'name': name, 'error': {'code': 'no_server'}};
      } else if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expected)) {
        out = {'ok': false, 'productId': productId, 'name': name, 'error': {'code': 'bad_request'}};
      } else {
        final dl = await link.download(productId, name);
        final announced = dl.serverSha256?.toLowerCase();
        if (announced != null && announced != expected) {
          out = {'ok': false, 'productId': productId, 'name': name, 'error': {'code': 'sha256_mismatch'}};
        } else {
          final saved = await _store.saveServerProductFile(productId, name, ext, dl.bytes, expected);
          out = saved['valid'] == true
              ? {'ok': true, 'productId': productId, 'name': name, 'path': saved['path'], 'sha256': saved['sha256']}
              : {'ok': false, 'productId': productId, 'name': name, 'error': {'code': saved['error'] ?? 'invalid_file'}};
        }
      }
    } catch (e) {
      out = {'ok': false, 'productId': productId, 'name': name, 'error': {'code': 'no_connection'}};
    }
    if (_disposed) return;
    _run('window.world && window.world.serverFileResult && window.world.serverFileResult(${jsonEncode(jsonEncode(out))})');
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
    // تغيّر التخطيط يعيد تركيب الـWebView: لا نوقف المحرك ولا نعيد إنشاء العالم، فقط نتأكد من استمرار الحلقة.
    if (_web != null && !_disposed) _kickResume();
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
    _stopServerSync();
    _cancelResumeKicks();
    _loadTimeout?.cancel();
    status.dispose();
  }
}

/// واجهة العالم داخل منصّة المجسم. تعرض حالة التحميل/الخطأ فوق الصفحة.
class WorldView extends StatelessWidget {
  WorldView({Key? key, required this.controller}) : super(key: key ?? controller.viewKey);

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
