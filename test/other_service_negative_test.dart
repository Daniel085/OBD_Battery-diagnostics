/// A negative response for another service (`7F 19 31` while a `22` read is
/// waiting): not an answer to this request, so not "this command was
/// rejected".
library;

import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/protocol/uds.dart';
import 'package:obd_battery_diagnostics/tools/signal_check.dart';
import 'package:obd_battery_diagnostics/tools/uds_scanner.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:test/test.dart';

final set = SignalSet.parse('''
{"vehicle": "other-service-test", "protocol": {"canFormat": "11bit"}, "commands": [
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
  group('a negative response for another service (7F 19 31 to a 22 read)', () {
    const other = '7EC 03 7F 19 31\r>';

    test('is not this command rejected', () async {
      final client = DiagnosticsClient(await replay({'224801': other}), set);
      await expectLater(
          client.read(set.commands.first),
          throwsA(isA<CommandFailure>().having(
              (f) => f.cause, 'cause', isNot(isA<UdsNegativeResponse>()))));
    });

    test('the signal check reports a failed read, not a rejection', () async {
      final checks = await SignalCheck.run(
          await replay({
            '224801': other,
            '224802': '7EC 03 7F 22 31\r>',
          }),
          set);
      expect(checks[0].status, CheckStatus.failed);
      expect(checks[0].nrc, isNull);
      expect(checks[1].status, CheckStatus.rejected);
      expect(checks[1].nrc, 0x31);
    });

    test('a sweep does not record it as the DID being out of range', () {
      final r = UdsScanner.classify(0x4801, [0x7F, 0x19, 0x31]);
      expect(r.status, DidStatus.malformed);
      expect(r.nrc, isNull);
    });
  });
}
