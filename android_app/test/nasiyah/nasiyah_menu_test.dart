import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/idrici_icons.dart';
import 'package:idrici_ai/nasiyah/code_release_downloader.dart';
import 'package:idrici_ai/nasiyah/nasiyah_menu.dart';

Widget _host(
        {NasiyahLoadRunner? runner,
        NasiyahLoadRunner? update,
        NasiyahFileSaver? saver}) =>
    MaterialApp(
      home: Scaffold(
          body: Center(
              child: NasiyahSunButton(
                  loadRunner: runner, updateRunner: update, fileSaver: saver))),
    );

const _zipFile = NasiyahOutputFile(
    kind: NasiyahOutputKind.zip,
    fileName: 'a2.zip',
    path: '/tmp/none/a2.zip',
    sizeBytes: 2048);
const _mdFile = NasiyahOutputFile(
    kind: NasiyahOutputKind.markdown,
    fileName: 'a2_report.md',
    path: '/tmp/none/a2_report.md',
    sizeBytes: 512);

Future<void> _open(WidgetTester t) async {
  await t.tap(find.byKey(NasiyahSunButton.buttonKey));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('sun icon shows and opens menu with two buttons', (t) async {
    await t.pumpWidget(_host());
    expect(find.byKey(NasiyahSunButton.buttonKey), findsOneWidget);
    expect(
        t
            .widget<IdriciIcon>(find.descendant(
                of: find.byKey(NasiyahSunButton.buttonKey),
                matching: find.byType(IdriciIcon)))
            .svg,
        IdriciIcons.sun);
    await _open(t);
    expect(find.text(nasiyahLoadPreviousLabel), findsOneWidget);
    expect(find.text(nasiyahUpdateLabel), findsOneWidget);
  });

  testWidgets('update: no longer a placeholder; success shows ZIP and MD icons',
      (t) async {
    final gate = Completer<NasiyahLoadOutcome>();
    await t.pumpWidget(_host(update: (onProgress) {
      onProgress(const NasiyahProgress('x', received: 25, total: 100));
      return gate.future;
    }));
    await _open(t);
    await t.tap(find.text(nasiyahUpdateLabel));
    await t.pump();
    await t.pump();
    expect(find.byKey(NasiyahSunButton.progressKey), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    gate.complete(const NasiyahLoadOutcome(
        NasiyahLoadStatus.success, 'تم تطبيق تطوير واحد',
        artifacts: [_zipFile, _mdFile]));
    await t.pumpAndSettle();
    expect(find.byKey(NasiyahSunButton.progressKey), findsNothing);
    expect(find.text('تم التطوير بنجاح'), findsOneWidget);
    expect(find.textContaining('تم تطبيق تطوير واحد'), findsOneWidget);
    expect(find.byKey(NasiyahSunButton.iconKey(NasiyahOutputKind.zip)),
        findsOneWidget);
    expect(find.byKey(NasiyahSunButton.iconKey(NasiyahOutputKind.markdown)),
        findsOneWidget);
    expect(
        t
            .widget<IdriciIcon>(
                find.byKey(NasiyahSunButton.iconKey(NasiyahOutputKind.zip)))
            .svg,
        IdriciIcons.folderZip);
    expect(
        t
            .widget<IdriciIcon>(find
                .byKey(NasiyahSunButton.iconKey(NasiyahOutputKind.markdown)))
            .svg,
        IdriciIcons.document);
    expect(find.text('ZIP'), findsOneWidget);
    expect(find.text('MD'), findsOneWidget);
    expect(find.text('a2.zip'), findsOneWidget);
    expect(find.text('a2_report.md'), findsOneWidget);
    expect(find.byKey(NasiyahSunButton.saveKey(NasiyahOutputKind.zip)),
        findsOneWidget);
    expect(find.byKey(NasiyahSunButton.saveKey(NasiyahOutputKind.markdown)),
        findsOneWidget);
  });

  testWidgets('update: each file is saved to the phone on its own button',
      (t) async {
    final saved = <String>[];
    await t.pumpWidget(_host(
      update: (_) async => const NasiyahLoadOutcome(
          NasiyahLoadStatus.success, 'تم',
          artifacts: [_zipFile, _mdFile]),
      saver: (file) async {
        saved.add(file.fileName);
        return file.kind == NasiyahOutputKind.markdown ? 'المجلد ممتلئ' : null;
      },
    ));
    await _open(t);
    await t.tap(find.text(nasiyahUpdateLabel));
    await t.pumpAndSettle();

    await t.tap(find.byKey(NasiyahSunButton.saveKey(NasiyahOutputKind.zip)));
    await t.pumpAndSettle();
    expect(saved, ['a2.zip']);
    expect(find.text('تم الحفظ إلى الهاتف'), findsOneWidget);

    await t
        .tap(find.byKey(NasiyahSunButton.saveKey(NasiyahOutputKind.markdown)));
    await t.pumpAndSettle();
    expect(saved, ['a2.zip', 'a2_report.md']);
    expect(find.text('المجلد ممتلئ'), findsOneWidget); // فشل أحدهما لا يلغي الآخر
    expect(find.text('تم الحفظ إلى الهاتف'), findsOneWidget);
  });

  testWidgets('update: failure and no-development show the message, no files',
      (t) async {
    for (final status in [
      NasiyahLoadStatus.failed,
      NasiyahLoadStatus.noDevelopment
    ]) {
      await t.pumpWidget(_host(
          update: (_) async => NasiyahLoadOutcome(status, 'سبب-${status.name}')));
      await _open(t);
      await t.tap(find.text(nasiyahUpdateLabel));
      await t.pumpAndSettle();
      expect(find.text('لم يكتمل'), findsOneWidget);
      expect(find.text('سبب-${status.name}'), findsOneWidget);
      expect(find.byKey(NasiyahSunButton.iconKey(NasiyahOutputKind.zip)),
          findsNothing);
      expect(find.byKey(NasiyahSunButton.iconKey(NasiyahOutputKind.markdown)),
          findsNothing);
      await t.tap(find.text('حسناً'));
      await t.pumpAndSettle();
    }
  });

  testWidgets('update: an exception in the runner is reported, not thrown',
      (t) async {
    await t.pumpWidget(_host(update: (_) async => throw StateError('boom')));
    await _open(t);
    await t.tap(find.text(nasiyahUpdateLabel));
    await t.pumpAndSettle();
    expect(find.text('لم يكتمل'), findsOneWidget);
    expect(find.textContaining('boom'), findsOneWidget);
  });

  testWidgets('load: shows progress then success message', (t) async {
    final gate = Completer<NasiyahLoadOutcome>();
    await t.pumpWidget(_host(runner: (onProgress) {
      onProgress(const NasiyahProgress('x', received: 50, total: 100));
      return gate.future;
    }));
    await _open(t);
    await t.tap(find.text(nasiyahLoadPreviousLabel));
    await t.pump();
    await t.pump();
    expect(find.byKey(NasiyahSunButton.progressKey), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    gate.complete(const NasiyahLoadOutcome(
        NasiyahLoadStatus.success, 'تم تنزيل الإصدار v1.0.0'));
    await t.pumpAndSettle();
    expect(find.byKey(NasiyahSunButton.progressKey), findsNothing);
    expect(find.text('تم بنجاح'), findsOneWidget);
    expect(find.textContaining('v1.0.0'), findsOneWidget);
  });

  testWidgets('load: failure and no-stable-release show clear message',
      (t) async {
    for (final status in [
      NasiyahLoadStatus.failed,
      NasiyahLoadStatus.noStableRelease
    ]) {
      await t.pumpWidget(_host(runner: (_) async => NasiyahLoadOutcome(
          status, status == NasiyahLoadStatus.failed ? 'فشل-س' : 'لا إصدار-س')));
      await _open(t);
      await t.tap(find.text(nasiyahLoadPreviousLabel));
      await t.pumpAndSettle();
      expect(find.text('لم يكتمل'), findsOneWidget);
      expect(
          find.text(status == NasiyahLoadStatus.failed ? 'فشل-س' : 'لا إصدار-س'),
          findsOneWidget);
      await t.tap(find.text('حسناً'));
      await t.pumpAndSettle();
    }
  });
}
