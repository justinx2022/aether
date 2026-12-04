import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:aether/l10n/generated/app_localizations.dart';

/// Exit reasons that mean the app died rather than was closed.
const _crashReasons = {
  'CRASH (Java)',
  'CRASH_NATIVE',
  'ANR (froze)',
  'LOW_MEMORY (killed)',
  'SIGNALED',
  'INITIALIZATION_FAILURE',
  'EXCESSIVE_RESOURCE_USAGE',
  'DEPENDENCY_DIED',
};

/// Whether Android's record of the last exit describes a crash worth showing.
@visibleForTesting
bool isCrashExit(Map<Object?, Object?> exit) =>
    _crashReasons.contains(exit['reason']) || exit['javaCrash'] != null;

/// The report shown on screen, from Android's exit record and the startup
/// steps the previous run reached.
@visibleForTesting
String formatCrashReport(Map<Object?, Object?> exit, String previousSteps) {
  final b = StringBuffer()
    ..writeln('Reason: ${exit['reason'] ?? 'not recorded'}')
    ..writeln('Detail: ${exit['description'] ?? '-'}')
    ..writeln(
      'Device: ${exit['device']}  Android API ${exit['sdk']}  '
      'ABIs ${exit['abis']}',
    )
    ..writeln(
      'RAM ${exit['ramMb']} MB  app heap ${exit['heapClassMb']} MB  '
      'low-RAM ${exit['lowRamDevice']}  used at death '
      '${((exit['pssKb'] as int? ?? 0) / 1024).round()} MB',
    )
    ..writeln()
    ..writeln('Last startup steps:')
    ..writeln(previousSteps.trim().isEmpty ? '(none recorded)' : previousSteps.trim());
  final java = exit['javaCrash'];
  if (java is String && java.isNotEmpty) {
    b
      ..writeln()
      ..writeln('Java stack:')
      ..writeln(java);
  }
  final trace = exit['trace'];
  if (trace is String && trace.isNotEmpty) {
    // One screen, for one photo: the lines that name what died.
    final telling = RegExp(
      r'\.so|abort|Abort|SIG[A-Z]+|signal|fault|Cause|Exception|Error',
    );
    final lines = trace
        .split('\n')
        .where(telling.hasMatch)
        .take(25)
        .toList();
    b
      ..writeln()
      ..writeln('Native trace:')
      ..writeln(lines.isEmpty ? trace.split('\n').take(25).join('\n') : lines.join('\n'));
  }
  return b.toString();
}

/// A file of startup steps written as each one begins, so the next launch can
/// say which step the app was on when it died. Each write is flushed: a
/// process killed a moment later keeps what was written.
class StartupTrail {
  StartupTrail._();
  static final instance = StartupTrail._();

  File? _file;
  final _clock = Stopwatch();

  /// The steps the previous run reached, read before this run overwrites them.
  String previousSteps = '';

  Future<void> init() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/startup_trail.txt');
      if (file.existsSync()) previousSteps = file.readAsStringSync();
      file.writeAsStringSync('', flush: true);
      _file = file;
      _clock.start();
      // A heartbeat for the first half minute shows how long the app lived.
      var beats = 0;
      Timer.periodic(const Duration(seconds: 1), (t) {
        beats++;
        if (beats > 30) {
          t.cancel();
          return;
        }
        step('alive');
      });
    } catch (_) {}
  }

  void step(String name) {
    final file = _file;
    if (file == null) return;
    try {
      file.writeAsStringSync(
        '${(_clock.elapsedMilliseconds / 1000).toStringAsFixed(1)}s $name\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }
}

/// Reads why the previous run ended and, if it crashed, shows the report once.
class CrashReporter {
  static const _channel = MethodChannel('dev.justin.aether/crash_report');

  static Future<void> showIfCrashed(GlobalKey<NavigatorState> navigatorKey) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final exit = await _channel.invokeMapMethod<Object?, Object?>('lastExit');
      if (exit == null || !isCrashExit(exit)) return;
      final stamp = '${exit['timestamp']}|${exit['javaCrash']?.hashCode}';
      final dir = await getApplicationSupportDirectory();
      final seen = File('${dir.path}/crash_report_seen.txt');
      if (seen.existsSync() && seen.readAsStringSync() == stamp) return;
      seen.writeAsStringSync(stamp, flush: true);
      unawaited(_channel.invokeMethod<void>('clearJavaCrash'));
      final report = formatCrashReport(exit, StartupTrail.instance.previousSteps);
      final context = navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(AppLocalizations.of(ctx)!.crashReportTitle),
          content: SizedBox(
            width: 900,
            child: SingleChildScrollView(
              child: SelectableText(
                '${AppLocalizations.of(ctx)!.crashReportInstruction}\n\n$report',
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              ),
            ),
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(AppLocalizations.of(ctx)!.close),
            ),
          ],
        ),
      );
    } catch (_) {}
  }
}
