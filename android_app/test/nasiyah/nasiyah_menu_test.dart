import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/idrici_icons.dart';
import 'package:idrici_ai/nasiyah/code_release_downloader.dart';
import 'package:idrici_ai/nasiyah/manual_zip_loader.dart' show NasiyahPrepared;
import 'package:idrici_ai/nasiyah/nasiyah_menu.dart';

// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).

const _zipFile = NasiyahOutputFile(
    kind: NasiyahOutputKind.zip,
    fileName: 'a3.zip',
    path: '/tmp/none/a3.zip',
    sizeBytes: 2048);
const _mdFile = NasiyahOutputFile(
    kind: NasiyahOutputKind.markdown,
    fileName: 'a3_report.md',
    path: '/tmp/none/a3_report.md',
    sizeBytes: 512);

Widget _host({
  NasiyahPrepareRunner? prepare,
  NasiyahDiscardRunner? discard,
  NasiyahPreparedDevelopRunner? develop,
  NasiyahFileSaver? saver,
}) =>
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: NasiyahSunButton(
            prepareRunner: prepare ??
                (_) async => const NasiyahPrepared.ok('ws1', 'my_project.zip', fileCount: 12),
            discardRunner: discard ?? (_) async => true,
            developRunner: develop ??
                (_, __) async => const NasiyahLoadOutcome(
                    NasiyahLoadStatus.success, 'تم',
                    artifacts: [_zipFile, _mdFile]),
            fileSaver: saver,
          ),
        ),
      ),
    );

Future<void> _open(WidgetTester t) async {
  await t.tap(find.byKey(NasiyahSunButton.buttonKey));
  await t.pumpAndSettle();
}

ElevatedButton _developButton(WidgetTester t) =>
    t.widget<ElevatedButton>(find.byKey(NasiyahSunButton.developKey));

void main() {
  testWidgets('sun icon opens the panel with the three sections', (t) async {
    await t.pumpWidget(_host());
    expect(
        t
            .widget<IdriciIcon>(find.descendant(
                of: find.byKey(NasiyahSunButton.buttonKey),
                matching: find.byType(IdriciIcon)))
            .svg,
        IdriciIcons.sun);
    await _open(t);
    expect(find.text(nasiyahLoadPreviousLabel), findsOneWidget);
    expect(find.text(nasiyahPickZipLabel), findsOneWidget);
    expect(find.text(nasiyahDevelopLabel), findsOneWidget);
    expect(find.byKey(NasiyahSunButton.newCodeKey), findsNothing);
  });

  testWidgets('develop is disabled until a ZIP is prepared', (t) async {
    await t.pumpWidget(_host());
    await _open(t);
    expect(_developButton(t).onPressed, isNull);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    expect(_developButton(t).onPressed, isNotNull);
  });

  testWidgets('prepare: hourglass + real progress, then file name with green check',
      (t) async {
    final gate = Completer<NasiyahPrepared>();
    await t.pumpWidget(_host(prepare: (onProgress) {
      onProgress(const NasiyahProgress('جارٍ الاستخراج', received: 25, total: 100));
      return gate.future;
    }));
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pump();
    expect(find.byIcon(Icons.hourglass_top), findsOneWidget);
    final bar = t.widget<LinearProgressIndicator>(
        find.byKey(NasiyahSunButton.prepareProgressKey));
    expect(bar.value, 0.25);
    expect(_developButton(t).onPressed, isNull);

    gate.complete(const NasiyahPrepared.ok('ws1', 'my_project.zip', fileCount: 3));
    await t.pumpAndSettle();
    expect(find.text('my_project.zip'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsWidgets);
    expect(find.byKey(NasiyahSunButton.deleteKey), findsOneWidget);
  });

  testWidgets('prepare failure shows the reason and keeps develop disabled', (t) async {
    await t.pumpWidget(_host(
        prepare: (_) async => const NasiyahPrepared.failed(NasiyahLoadOutcome(
            NasiyahLoadStatus.failed, 'ليس ZIP صالحاً'))));
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    expect(find.text('ليس ZIP صالحاً'), findsOneWidget);
    expect(_developButton(t).onPressed, isNull);
  });

  testWidgets('delete empties the Nasiyah and re-disables develop', (t) async {
    String? discarded;
    await t.pumpWidget(_host(discard: (id) async {
      discarded = id;
      return true;
    }));
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    await t.tap(find.byKey(NasiyahSunButton.deleteKey));
    await t.pumpAndSettle();
    expect(discarded, 'ws1');
    expect(find.byKey(NasiyahSunButton.pickKey), findsOneWidget);
    expect(_developButton(t).onPressed, isNull);
  });

  testWidgets('develop shows only real stages; success reveals new-code window',
      (t) async {
    final gate = Completer<NasiyahLoadOutcome>();
    await t.pumpWidget(_host(develop: (_, onProgress) {
      onProgress(const NasiyahProgress('تحليل',
          stageFraction: 0.08, stage: 'analysis'));
      onProgress(const NasiyahProgress('تعديل', stageFraction: 0.4, stage: 'edit'));
      return gate.future;
    }));
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    await t.tap(find.byKey(NasiyahSunButton.developKey));
    await t.pump();
    expect(find.byIcon(Icons.hourglass_top), findsOneWidget); // المرحلة الجارية فقط
    final bar = t.widget<LinearProgressIndicator>(
        find.byKey(NasiyahSunButton.developProgressKey));
    expect(bar.value, 0.4);
    expect(find.byKey(NasiyahSunButton.newCodeKey), findsNothing);

    gate.complete(const NasiyahLoadOutcome(NasiyahLoadStatus.success, 'تم',
        artifacts: [_zipFile, _mdFile]));
    await t.pumpAndSettle();
    expect(find.byKey(NasiyahSunButton.newCodeKey), findsOneWidget);
    await t.ensureVisible(find.byKey(NasiyahSunButton.newCodeKey));
    await t.tap(find.byKey(NasiyahSunButton.newCodeKey));
    await t.pumpAndSettle();
    expect(find.byKey(NasiyahSunButton.newCodeDialogKey), findsOneWidget);
    expect(find.byKey(NasiyahSunButton.artifactKey(NasiyahOutputKind.zip)), findsOneWidget);
    expect(find.byKey(NasiyahSunButton.artifactKey(NasiyahOutputKind.markdown)), findsOneWidget);
    await t.tap(find.byKey(NasiyahSunButton.backKey));
    await t.pumpAndSettle();
    expect(find.byKey(NasiyahSunButton.newCodeDialogKey), findsNothing);
  });

  testWidgets('a skipped stage is not shown as success', (t) async {
    await t.pumpWidget(_host(
        develop: (_, __) async => const NasiyahLoadOutcome(
            NasiyahLoadStatus.success, 'تم',
            artifacts: [_zipFile, _mdFile],
            warnings: ['الاختبارات لم تُنفَّذ'],
            skippedStages: ['test'])));
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    await t.tap(find.byKey(NasiyahSunButton.developKey));
    await t.pumpAndSettle();
    expect(find.text('الاختبارات لم تُنفَّذ'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });

  testWidgets('failure: no new-code button, reason shown, diagnostic MD offered',
      (t) async {
    await t.pumpWidget(_host(
        develop: (_, __) async => const NasiyahLoadOutcome(
            NasiyahLoadStatus.failed, 'لا نموذج مهيّأ',
            artifacts: [_mdFile])));
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    await t.tap(find.byKey(NasiyahSunButton.developKey));
    await t.pumpAndSettle();
    expect(find.text('لا نموذج مهيّأ'), findsOneWidget);
    expect(find.byKey(NasiyahSunButton.newCodeKey), findsNothing);
    expect(find.byKey(NasiyahSunButton.artifactKey(NasiyahOutputKind.markdown)), findsOneWidget);
    expect(find.byIcon(Icons.cancel), findsWidgets);
  });

  testWidgets('develop is not offered again after success', (t) async {
    await t.pumpWidget(_host());
    await _open(t);
    await t.tap(find.byKey(NasiyahSunButton.pickKey));
    await t.pumpAndSettle();
    await t.tap(find.byKey(NasiyahSunButton.developKey));
    await t.pumpAndSettle();
    expect(_developButton(t).onPressed, isNull);
  });
}
