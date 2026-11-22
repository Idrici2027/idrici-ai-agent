import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import 'backup/backup_migration_startup_recovery.dart'
    show MigrationStartupRecovery;
import 'home_screen.dart';

/// [migrationRecovery] (optional): the existing migration recovery, run once
/// before the app starts using the Live database. It never throws; if it
/// cannot finish, recovery files are preserved and the next start retries.
void main({MigrationStartupRecovery? migrationRecovery}) {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // An unexpected error must never close the app.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Unhandled error: $error\n$stack');
      return true;
    };

    try {
      await migrationRecovery?.run();
    } catch (_) {}

    runApp(const IdriciApp());
  }, (error, stack) {
    debugPrint('Zone error: $error\n$stack');
  });
}

class IdriciApp extends StatelessWidget {
  const IdriciApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Idrici AI',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF10131A),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF54D6B0),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}
