import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/methods/methods.dart';

// اختبارات الاختيار التلقائي للأسلوب (C24).
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/methods/method_selector_test.dart

void main() {
  group('اختيار السلامة: SHA-256 مقابل CRC-32', () {
    test('ملف بلا شروط ← SHA-256 (الأقوى ضماناً) وCRC-32 بديل صالح', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.file},
      ));
      expect(s.hasSuitableMethod, isTrue);
      expect(s.chosen!.id, 'builtin:sha-256 checksum');
      final crc = s.alternatives
          .singleWhere((a) => a.id == 'builtin:crc-32 integrity check');
      expect(crc.verdict, MethodVerdict.viableAlternative);
    });

    test('طلب الأخف ← CRC-32', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.bytes},
        preferLightweight: true,
      ));
      expect(s.chosen!.id, 'builtin:crc-32 integrity check');
    });

    test('مخرج CRC-32 مطلوب ← SHA-256 يُرفض لأنه لا ينتجه', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.bytes},
        requiredOutputs: {MethodOutput.crc32Value},
      ));
      expect(s.chosen!.id, 'builtin:crc-32 integrity check');
      final sha = s.alternatives
          .singleWhere((a) => a.id == 'builtin:sha-256 checksum');
      expect(sha.verdict, MethodVerdict.rejected);
      expect(sha.reasons.any((r) => r.startsWith('المخرجات')), isTrue);
    });

    test('مقاومة التصادم ← CRC-32 يُرفض ويبقى SHA-256', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.bytes},
        needs: {MethodNeed.collisionResistance},
        preferLightweight: true,
      ));
      expect(s.chosen!.id, 'builtin:sha-256 checksum');
    });

    test('مقاومة العبث ← لا أسلوب مناسب ولا اختيار مخترَع', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.bytes},
        needs: {MethodNeed.tamperResistance},
      ));
      expect(s.hasSuitableMethod, isFalse);
      expect(s.chosen, isNull);
      expect(s.alternatives.length, 2);
      expect(
        s.alternatives.every((a) => a.verdict == MethodVerdict.rejected),
        isTrue,
      );
      expect(s.explanationAr, contains('لا يوجد أسلوب مناسب'));
    });

    test('بلا مدخلات متاحة ← لا أسلوب مناسب', () {
      final s = selectMethodFor(
        const MethodTask(goal: MethodGoal.verifyIntegrity),
      );
      expect(s.chosen, isNull);
    });

    test('البصمة الحتمية ← SHA-256 وحده', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.fingerprintContent,
        availableInputs: {MethodInput.text},
      ));
      expect(s.chosen!.id, 'builtin:sha-256 checksum');
      expect(s.alternatives, isEmpty);
    });
  });

  group('أرشيف ZIP والكتابة الذرّية', () {
    test('قراءة أرشيف ZIP ← القارئ', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.readReleaseZip,
        availableInputs: {MethodInput.zipFile},
        requiredOutputs: {MethodOutput.archiveEntryBytes},
      ));
      expect(
        s.chosen!.id,
        'builtin:raw deflate inflate via dart:io zlibdecoder',
      );
    });

    test('الاستخراج إلى القرص ← لا أسلوب مناسب (القارئ لا يكتب)', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.readReleaseZip,
        availableInputs: {MethodInput.zipFile},
        needs: {MethodNeed.extractToDisk},
      ));
      expect(s.chosen, isNull);
    });

    test('حفظ حالة صغيرة نصية ← الكتابة الذرّية', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.persistSmallState,
        availableInputs: {MethodInput.text},
        requiredOutputs: {MethodOutput.persistedFile},
      ));
      expect(
        s.chosen!.id,
        'builtin:atomic file write (temp file then rename)',
      );
    });

    test('بيانات كبيرة أو كتابة متكررة ← لا أسلوب مناسب', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.persistSmallState,
        availableInputs: {MethodInput.text},
        needs: {MethodNeed.largeOrFrequentData},
      ));
      expect(s.chosen, isNull);
    });
  });

  group('عمليات مكتبة الأساليب', () {
    test('البحث والتعلّم يحتاج الخادم', () {
      final offline = selectMethodFor(const MethodTask(
        goal: MethodGoal.learnMethod,
        availableInputs: {MethodInput.methodRecord},
      ));
      expect(offline.chosen, isNull);

      final online = selectMethodFor(const MethodTask(
        goal: MethodGoal.learnMethod,
        availableInputs: {
          MethodInput.methodRecord,
          MethodInput.serverConnection,
        },
      ));
      expect(online.chosen!.id, 'library:research');
    });

    test('الشرح بلا اتصال يكفيه شرح محفوظ، والتعمّق يُرفض', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.explainMethod,
        availableInputs: {
          MethodInput.learnedMethodRecord,
          MethodInput.cachedExplanation,
        },
      ));
      expect(s.chosen!.id, 'library:explain');
      final deepen =
          s.alternatives.singleWhere((a) => a.id == 'library:deepen');
      expect(deepen.verdict, MethodVerdict.rejected);
    });

    test('نتيجة التصحيح المطلوبة بلا إجابات ← لا أسلوب مناسب', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.examineMethod,
        availableInputs: {
          MethodInput.learnedMethodRecord,
          MethodInput.serverConnection,
        },
        requiredOutputs: {MethodOutput.gradingResult},
      ));
      expect(s.chosen, isNull);
    });

    test('نتيجة التصحيح مع الامتحان والإجابات ← gradeExam', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.examineMethod,
        availableInputs: {
          MethodInput.learnedMethodRecord,
          MethodInput.generatedExam,
          MethodInput.examAnswers,
          MethodInput.serverConnection,
        },
        requiredOutputs: {MethodOutput.gradingResult},
      ));
      expect(s.chosen!.id, 'library:exam-grade');
    });

    test('التقدّم والحذف والإضافة والمزامنة', () {
      expect(
        selectMethodFor(const MethodTask(
          goal: MethodGoal.summarizeProgress,
          availableInputs: {MethodInput.methodRecord},
        )).chosen!.id,
        'library:progress',
      );
      expect(
        selectMethodFor(const MethodTask(
          goal: MethodGoal.removeMethod,
          availableInputs: {MethodInput.methodRecord},
        )).chosen!.id,
        'library:delete',
      );
      expect(
        selectMethodFor(const MethodTask(
          goal: MethodGoal.registerMethod,
          availableInputs: {MethodInput.methodName},
        )).chosen!.id,
        'library:add-name',
      );
      expect(
        selectMethodFor(const MethodTask(
          goal: MethodGoal.syncMethods,
          availableInputs: {
            MethodInput.methodRegistry,
            MethodInput.serverConnection,
          },
        )).chosen!.id,
        'library:sync-when-online',
      );
    });
  });

  group('عدم اختراع الاختيار وعدم التنفيذ', () {
    test('هدف غير موثَّق ← لا أسلوب مناسب بلا بدائل', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.other,
        availableInputs: {MethodInput.bytes},
      ));
      expect(s.chosen, isNull);
      expect(s.alternatives, isEmpty);
      expect(s.notes.any((n) => n.contains('لم يُخترع اختيار')), isTrue);
    });

    test('أسلوب منفَّذ غير مسجَّل في السجل لا يُختار', () {
      final s = selectMethodFor(
        const MethodTask(
          goal: MethodGoal.verifyIntegrity,
          availableInputs: {MethodInput.bytes},
        ),
        builtInMethods: const <RegisteredMethod>[],
      );
      expect(s.chosen, isNull);
      expect(s.notes.any((n) => n.contains('غير مسجَّل')), isTrue);
    });

    test('الاختيار لا ينفّذ: executed=false والنتيجة قابلة للتسلسل', () {
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.file},
        description: 'بصمة ملف نسخة احتياطية',
      ));
      expect(s.executed, isFalse);
      final json = jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>;
      expect(json['executed'], false);
      expect(json['has_suitable_method'], true);
      expect(s.summaryAr(), contains('SHA-256'));
    });

    test('الاقتراحات غير المنفَّذة لا تُختار أبداً', () {
      final suggestedIds = {
        for (final e in MethodDirectory().suggested()) e.id,
      };
      for (final goal in MethodGoal.values) {
        final s = selectMethodFor(MethodTask(
          goal: goal,
          availableInputs: MethodInput.values.toSet(),
        ));
        expect(suggestedIds.contains(s.chosen?.id), isFalse);
      }
    });
  });

  group('اتساق الجدول مع المشروع', () {
    test('كل أسلوب منفَّذ في الجدول موجود في السجل وله ملف توثيق', () {
      final registered = {
        for (final m in builtInRegisteredMethods) normalizeMethodName(m.name),
      };
      for (final p in methodSelectorProfiles) {
        final name = p.registeredName;
        if (name != null) {
          expect(registered.contains(normalizeMethodName(name)), isTrue,
              reason: name);
        }
        expect(File('lib/methods/docs/${p.docFile}').existsSync(), isTrue,
            reason: p.docFile);
      }
    });

    test('كل أسلوب منفَّذ في السجل له ملف تعريف في الجدول', () {
      final profiled = {
        for (final p in methodSelectorProfiles)
          if (p.registeredName != null) normalizeMethodName(p.registeredName!),
      };
      for (final m in builtInRegisteredMethods) {
        expect(profiled.contains(normalizeMethodName(m.name)), isTrue,
            reason: m.name);
      }
    });

    test('معرّف المنفَّذ المختار هو معرّف MethodEntry نفسه', () {
      final ids = {for (final e in MethodDirectory().builtIn()) e.id};
      final s = selectMethodFor(const MethodTask(
        goal: MethodGoal.verifyIntegrity,
        availableInputs: {MethodInput.file},
      ));
      expect(ids.contains(s.chosen!.id), isTrue);
    });

    test('معرّفات عمليات المكتبة فريدة', () {
      final ids = [
        for (final p in methodSelectorProfiles)
          if (p.libraryId != null) p.libraryId!,
      ];
      expect(ids.toSet().length, ids.length);
    });
  });
}
