import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/local_backup.dart';
import 'package:idrici_ai/sync_consent.dart';

// اختبارات C5B5: نطاق الموافقة. موافقة مزامنة المحادثات منفصلة عن موافقة إرسال
// الذكريات والتجارب والمهارات، ولا يخرج من الهاتف إلا ما وافق عليه المستخدم صراحة،
// والرفض يُبقي كل شيء محلياً دون فقد.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).
// مسارات الموافقة والرفض والإرسال وحدها؛ بقية المجموعة لم تُمسّ.

/// خادم وهمي فارغ يسجّل كل طلب: محادثات في `conversations`، وعناصر العقل في
/// `memories`/`experiences`/`skills`. قراءة `backup` تُحصى لأن القراءة لأجل
/// عناصر العقل لا تجوز بلا موافقتها.
class _Server extends ChatApi {
  final List<Map<String, dynamic>> requests = [];
  Map<String, dynamic> backupData = {};
  int listCalls = 0;
  int backupCalls = 0;

  @override
  Future<List<SavedConversation>> listConversations() async {
    listCalls++;
    return [];
  }

  @override
  Future<Map<String, dynamic>> backup({
    double? since,
    bool includeConversations = true,
  }) async {
    backupCalls++;
    return Map<String, dynamic>.from(backupData);
  }

  @override
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) async {
    requests.add(data);
    return {};
  }

  Set<String> get sentKeys => {for (final r in requests) ...r.keys};
}

Future<bool> _yes() async => true;
Future<bool> _no() async => false;

/// هاتف فيه محادثة ومعلّقة وذكرى وتجربة ومهارة (تُدخل عبر pull من خادم مصدر).
Future<LocalBackup> _phone(
  Directory dir, {
  Future<bool> Function()? conversations,
  Future<bool> Function()? brain,
}) async {
  final b = LocalBackup(
    baseDirectory: () async => dir,
    uploadConsent: conversations,
    brainUploadConsent: brain,
  );
  await b.load();
  final source = _Server()
    ..backupData = {
      'conversations': [],
      'memories': [
        {'id': 1, 'content': 'ذكرى'}
      ],
      'experiences': [
        {'id': 2, 'content': 'تجربة'}
      ],
      'skills': [
        {'id': 3, 'content': 'مهارة'}
      ],
      'server_time': 10.0,
    };
  await b.pull(source);
  await Future<void>.delayed(const Duration(milliseconds: 50));
  b.recordTurn('s1', 'سؤال', 'جواب');
  await b.recordPendingMessage('s1', 'كتبتها بلا إنترنت');
  return b;
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('c5b5_consent_'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('الموافقات ملفات مستقلة', () {
    test('ملف عناصر العقل غير ملف المحادثات وغير ملف الأسئلة المؤجلة', () {
      expect(SyncConsentStore.brainFileName, isNot(SyncConsentStore.fileName));
      expect(SyncConsentStore.brainFileName,
          isNot(SyncConsentStore.deferredFileName));
    });

    test('منح موافقة المحادثات لا يمنح موافقة العقل ولا العكس', () async {
      final conv = SyncConsentStore(
          file: () async => File('${dir.path}/${SyncConsentStore.fileName}'));
      final brain = SyncConsentStore(fileName: SyncConsentStore.brainFileName,
          file: () async => File('${dir.path}/${SyncConsentStore.brainFileName}'));
      await conv.write(SyncConsent.granted);
      expect(await brain.isGranted(), isFalse);
      expect(await brain.read(), SyncConsent.unasked);
      await brain.write(SyncConsent.declined);
      expect(await conv.isGranted(), isTrue);
    });
  });

  group('المحادثات وحدها: لا تخرج الذكريات والتجارب والمهارات', () {
    test('موافقة محادثات فقط: يُرسل المحادثة وحدها ولا يُقرأ العقل من الخادم',
        () async {
      final b = await _phone(dir, conversations: _yes, brain: _no);
      final api = _Server();
      final r = await b.restoreMissing(api);

      expect(r.blockedByConsent, isFalse);
      expect(r.brainBlockedByConsent, isTrue);
      expect(api.sentKeys, {'conversations'});
      expect(api.backupCalls, 0);
      expect(r.memoriesSent + r.experiencesSent + r.skillsSent, 0);
      expect(b.hasUploadableBrainItems, isTrue); // باقية على الهاتف
    });

    test('بلا بوابة عقل إطلاقاً (الغياب = لا إرسال)', () async {
      final b = await _phone(dir, conversations: _yes);
      final api = _Server();
      await b.restoreMissing(api);
      expect(api.sentKeys, {'conversations'});
    });

    test('بوابة العقل ترمي = لا إرسال للعقل', () async {
      final b = await _phone(dir,
          conversations: _yes, brain: () async => throw StateError('x'));
      final api = _Server();
      final r = await b.restoreMissing(api);
      expect(r.brainBlockedByConsent, isTrue);
      expect(api.sentKeys, {'conversations'});
    });
  });

  group('العقل وحده: لا تخرج المحادثات ولا الرسائل المعلّقة', () {
    test('موافقة عقل فقط: يُرسل الثلاثة ولا يُستعلم عن المحادثات', () async {
      final b = await _phone(dir, conversations: _no, brain: _yes);
      final api = _Server();
      final r = await b.restoreMissing(api);

      expect(r.blockedByConsent, isTrue);
      expect(r.brainBlockedByConsent, isFalse);
      expect(api.listCalls, 0);
      expect(api.requests.length, 1);
      expect(api.sentKeys, {'memories', 'experiences', 'skills'});
      expect((r.memoriesSent, r.experiencesSent, r.skillsSent), (1, 1, 1));

      // المحادثة والرسالة المعلّقة لم تُمسّا.
      final p = b.pendingMessages('s1').single;
      expect(p.state, PendingSyncState.pending);
      expect(p.attempts, 0);
      expect(b.details('s1')!.messages.length, 3);
    });
  });

  group('الرفض يُبقي كل شيء محلياً دون فقد', () {
    for (final gate in <String, Future<bool> Function()?>{
      'رفض': _no,
      'لم يُسأل (بلا بوابة)': null,
    }.entries) {
      test('${gate.key}: لا طلب شبكة، وكل البيانات باقية بعد إعادة التشغيل',
          () async {
        final b = await _phone(dir, conversations: gate.value, brain: gate.value);
        final api = _Server();
        final r = await b.restoreMissing(api);

        expect(r.blockedByConsent, isTrue);
        expect(r.brainBlockedByConsent, isTrue);
        expect(api.requests, isEmpty);
        expect(api.listCalls, 0);
        expect(api.backupCalls, 0);

        await b.flush();
        final again = await _phone2(dir);
        expect(again.hasUploadableBrainItems, isTrue);
        expect(again.pendingMessages('s1').single.text, 'كتبتها بلا إنترنت');
      });
    }

    test('الموافقة لاحقاً ترسل ما بقي محفوظاً', () async {
      var conv = false;
      var brain = false;
      final b = await _phone(dir,
          conversations: () async => conv, brain: () async => brain);
      final api = _Server();
      await b.restoreMissing(api);
      expect(api.requests, isEmpty);

      conv = true;
      brain = true;
      final r = await b.restoreMissing(api);
      expect(r.blockedByConsent, isFalse);
      expect(r.brainBlockedByConsent, isFalse);
      expect(api.sentKeys, {'conversations', 'memories', 'experiences', 'skills'});
      expect(b.hasUnsyncedMessages, isFalse);
    });
  });

  group('سحب الموافقة أثناء الرفع', () {
    test('تُفحص بوابة العقل قبل الإرسال مباشرة', () async {
      var calls = 0;
      final b = await _phone(dir, conversations: _no, brain: () async {
        calls++;
        return calls == 1; // مقبولة عند البدء، مسحوبة قبل الإرسال
      });
      final api = _Server();
      final r = await b.restoreMissing(api);
      expect(api.requests, isEmpty);
      expect(r.brainBlockedByConsent, isTrue);
    });
  });

  group('أسئلة الموافقة لا تتداخل', () {
    test('من عنده محادثات فقط لا يُسأل عن العقل، والعكس', () async {
      final onlyConv = LocalBackup(baseDirectory: () async => dir);
      await onlyConv.load();
      onlyConv.recordTurn('s1', 'س', 'ج');
      expect(onlyConv.hasUploadableConversations, isTrue);
      expect(onlyConv.hasUploadableBrainItems, isFalse);
    });
  });

  group('لا تغيير في الوظائف السابقة', () {
    test('restoreConversation تتبع موافقة المحادثات وحدها', () async {
      final b = await _phone(dir, conversations: _yes, brain: _no);
      final api = _Server();
      expect(await b.restoreConversation(api, 's1'), isTrue);
      expect(api.sentKeys, {'conversations'});

      final denied = await _phone2(dir, conversations: _no, brain: _yes);
      final api2 = _Server();
      expect(await denied.restoreConversation(api2, 's1'), isFalse);
      expect(api2.requests, isEmpty);
    });
  });
}

Future<LocalBackup> _phone2(
  Directory dir, {
  Future<bool> Function()? conversations,
  Future<bool> Function()? brain,
}) async {
  final b = LocalBackup(
    baseDirectory: () async => dir,
    uploadConsent: conversations,
    brainUploadConsent: brain,
  );
  await b.load();
  return b;
}
