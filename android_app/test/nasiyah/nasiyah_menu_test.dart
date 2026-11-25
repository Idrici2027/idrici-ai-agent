import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/code_release_downloader.dart';
import 'package:idrici_ai/nasiyah/nasiyah_menu.dart';

Widget _host([NasiyahLoadRunner? runner]) => MaterialApp(
      home: Scaffold(
          body: Center(child: NasiyahSunButton(loadRunner: runner))),
    );

Future<void> _open(WidgetTester t) async {
  await t.tap(find.byKey(NasiyahSunButton.buttonKey));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('sun icon shows and opens menu with two buttons', (t) async {
    await t.pumpWidget(_host());
    expect(find.text('☀️'), findsOneWidget);
    await _open(t);
    expect(find.text(nasiyahLoadPreviousLabel), findsOneWidget);
    expect(find.text(nasiyahUpdateLabel), findsOneWidget);
  });

  testWidgets('update button is unchanged: later-phase notice', (t) async {
    await t.pumpWidget(_host());
    await _open(t);
    await t.tap(find.text(nasiyahUpdateLabel));
    await t.pumpAndSettle();
    expect(find.textContaining(nasiyahLaterNotice), findsOneWidget);
  });

  testWidgets('load: shows progress then success message', (t) async {
    final gate = Completer<NasiyahLoadOutcome>();
    await t.pumpWidget(_host((onProgress) {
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
      await t.pumpWidget(_host((_) async => NasiyahLoadOutcome(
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
