/// A single frame shorter than the length it declares (a line cut short on
/// the way from the adapter): a failure of that one read. The poll and the
/// DID sweep go on to the next request.
library;

import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/tools/uds_scanner.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:test/test.dart';

final set = SignalSet.parse('''
{"vehicle": "truncated-frame-test", "protocol": {"canFormat": "11bit"}, "commands": [
  {"hdr": "7E4", "rax": "7EC", "cmd": {"22": "4801"},
   "signals": [{"id": "A", "name": "a", "fmt": {"len": 16}}]},
  {"hdr": "7E4", "rax": "7EC", "cmd": {"22": "4802"},
   "signals": [{"id": "B", "name": "b", "fmt": {"len": 16}}]}
]}''');

Future<ReplaySource> replay(Map<String, String> script) async {
  final source = ReplaySource(script);
  await source.connect();
  return source;
}

void main() {
  group('a single frame shorter than its declared length', () {
    // Declares 5 bytes, the line was cut after 2.
    const truncated = '7EC 05 62 48\r>';

    test('fails that read with a format error; the poll carries on', () async {
      final client = DiagnosticsClient(
          await replay({
            '224801': truncated,
            '224802': '7EC 05 62 48 02 12 34\r>',
          }),
          set);
      await expectLater(
          client.read(set.commands.first),
          throwsA(isA<CommandFailure>()
              .having((f) => f.cause, 'cause', isA<FormatException>())));

      final failures = <CommandFailure>[];
      final readings = await client.readAll(onFailure: failures.add);
      expect(readings.keys, ['B']);
      expect(failures.single.command, set.commands.first);
    });

    test('is one malformed DID in a sweep, which goes on to the next',
        () async {
      final scanner = UdsScanner(
        source: await replay({
          '224800': '7EC 05 62 48 00 00 01\r>',
          '224801': truncated,
          '224802': '7EC 05 62 48 02 12 34\r>',
        }),
        requestHeader: '7E4',
        responseFilter: '7EC',
      );
      final results = <DidScanResult>[];
      final hits = await scanner.sweep(
          startDid: 0x4800, endDid: 0x4802, onResult: results.add);
      expect(results.map((r) => r.status),
          [DidStatus.responded, DidStatus.malformed, DidStatus.responded]);
      expect(hits.map((h) => h.didHex), ['4800', '4802']);
    });
  });
}
