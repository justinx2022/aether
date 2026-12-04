import 'package:aether/core/diagnostics/crash_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a native crash or a memory kill is reported; a user close is not', () {
    expect(isCrashExit({'reason': 'CRASH_NATIVE'}), isTrue);
    expect(isCrashExit({'reason': 'LOW_MEMORY (killed)'}), isTrue);
    expect(isCrashExit({'reason': 'USER_REQUESTED'}), isFalse);
    expect(isCrashExit({'reason': 'EXIT_SELF'}), isFalse);
  });

  test('a saved Java stack counts even when Android recorded no reason', () {
    expect(isCrashExit({'javaCrash': 'java.lang.IllegalStateException'}), isTrue);
  });

  test('the report puts reason and last steps first and trims the trace', () {
    final trace = [
      for (var i = 0; i < 200; i++) 'noise line $i',
      'Abort message: out of memory',
      '/data/app/lib/arm/libflutter.so',
    ].join('\n');
    final report = formatCrashReport(
      {
        'reason': 'CRASH_NATIVE',
        'description': 'crash',
        'device': 'TCL Smart TV Pro',
        'sdk': 30,
        'abis': 'armeabi-v7a,armeabi',
        'ramMb': 1500,
        'heapClassMb': 192,
        'lowRamDevice': false,
        'pssKb': 400 * 1024,
        'trace': trace,
      },
      '0.0s main\n4.8s jc2 webview starting\n',
    );
    expect(report.indexOf('Reason: CRASH_NATIVE'), 0);
    expect(report, contains('4.8s jc2 webview starting'));
    expect(report, contains('libflutter.so'));
    expect(report, contains('Abort message'));
    expect(report, isNot(contains('noise line')));
    expect(report, contains('used at death 400 MB'));
  });
}
