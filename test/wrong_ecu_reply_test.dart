/// A reply that carries frames of more than one ECU: only the frames of the
/// ECU the command names (`rax`) are this command's answer.
///
/// The Lyriq group replays captures/lyriq-j1979-pids.txt, where six ECUs
/// answered the functional `0142` with six different voltages.
library;

import 'dart:io';

import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/tools/uds_scanner.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/elm327_protocol.dart';
import 'package:test/test.dart';

/// The reply to [request] in the Pi capture, one frame per line again (the
/// capture script dropped the line breaks between frames).
String capturedLyriqReply(String request) {
  final line = File('captures/lyriq-j1979-pids.txt')
      .readAsLinesSync()
      .firstWhere((l) => l.startsWith('$request '));
  final raw = line.substring(line.indexOf('RAW:') + 4).replaceAll('>', '');
  return '${raw.trim().split(RegExp('(?=18DAF1)')).join('\r')}\r>';
}

Future<DiagnosticsClient> clientFor(
    SignalSet set, Map<String, String> script) async {
  final source = ReplaySource(script);
  await source.connect();
  return DiagnosticsClient(source, set);
}

Command commandOf(SignalSet set, String signalId) =>
    set.commands.firstWhere((c) => c.signals.any((s) => s.id == signalId));

/// One 16-bit value read from ECU 7EC, optionally without naming it.
SignalSet oneDid({String? rax = '7EC'}) => SignalSet.parse('''
{"vehicle": "two-ecu-test", "protocol": {"canFormat": "11bit"}, "commands": [
  {"hdr": "7E4", ${rax == null ? '' : '"rax": "$rax",'} "cmd": {"22": "4801"},
   "signals": [{"id": "X", "name": "x", "fmt": {"len": 16}}]}
]}''');

void main() {
  group('framesFromEcu', () {
    const a = ElmFrame(canId: '7EC', data: [0x03, 0x62, 0x48, 0x01]);
    const b = ElmFrame(canId: '7E8', data: [0x03, 0x62, 0x48, 0x01]);

    test('keeps the frames whose id is the rax', () {
      expect(framesFromEcu([a, b], rax: '7EC'), [a]);
      expect(framesFromEcu([a, b], rax: '7ec'), [a]);
      expect(framesFromEcu([a, b], rax: '07E8'), [b]);
      expect(framesFromEcu([a, b], rax: '7EA'), isEmpty);
    });

    test('keeps everything without a usable rax', () {
      expect(framesFromEcu([a, b]), [a, b]);
      expect(framesFromEcu([a, b], rax: ''), [a, b]);
      expect(framesFromEcu([a, b], rax: '7EX'), [a, b]);
    });

    test('extended addressing: the first data byte is the tester address', () {
      const ours = ElmFrame(canId: '607', data: [0xF1, 0x03, 0x62, 0xDD, 0xBC]);
      const other =
          ElmFrame(canId: '607', data: [0xF4, 0x03, 0x62, 0xDD, 0xBC]);
      const dme = ElmFrame(canId: '612', data: [0xF1, 0x03, 0x62, 0xDD, 0xBC]);
      expect(testerAddressOf('6F1'), 0xF1);
      expect(testerAddressOf(null), isNull);
      expect(
          framesFromEcu([other, dme, ours],
              rax: '607', addressByte: testerAddressOf('6F1')),
          [ours]);
    });
  });

  group('Lyriq: six ECUs answer the functional 0142 (capture)', () {
    final set = SignalSet.parse(
        File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync());

    test('the capture holds six answers, ECU 17 neither first nor last', () {
      final ids = parseFrames(capturedLyriqReply('0142'), is29Bit: true)
          .map((f) => f.canId)
          .toList();
      expect(ids, hasLength(6));
      expect(ids.sublist(1, 5), contains('18DAF117'));
    });

    test('the 12 V reading is the one from ECU 17 (rax 18DAF117)', () async {
      final client = await clientFor(set, {'0142': capturedLyriqReply('0142')});
      final command = commandOf(set, 'CONTROL_MODULE_VOLTAGE');
      expect(command.rax, '18DAF117');
      final readings = await client.read(command);
      // ECU 17 sent 36 2F = 13.871 V; the last frame (ECU 28) says 14.214 V.
      expect(readings.single.value, closeTo(13.871, 1e-9));
    });
  });

  group('11-bit: another ECU in the same reply', () {
    const wanted = '7EC 05 62 48 01 12 34';
    const stranger = '7E8 05 62 48 01 56 78';

    test('either order gives the value of the ECU that was asked', () async {
      for (final reply in ['$wanted\r$stranger\r>', '$stranger\r$wanted\r>']) {
        final set = oneDid();
        final client = await clientFor(set, {'224801': reply});
        final readings = await client.read(set.commands.single);
        expect(readings.single.value, 0x1234, reason: reply);
      }
    });

    test('a stranger\'s frame inside a multi-frame reply is left out',
        () async {
      final set = SignalSet.parse('''
{"vehicle": "two-ecu-test", "protocol": {"canFormat": "11bit"}, "commands": [
  {"hdr": "7E4", "rax": "7EC", "cmd": {"22": "4801"},
   "signals": [{"id": "X", "name": "x", "fmt": {"bix": 48, "len": 16}}]}
]}''');
      final client = await clientFor(set, {
        '224801': '7EC 10 0B 62 48 01 01 02 03\r'
            '$stranger\r'
            '7EC 21 04 05 06 AB CD AA\r>',
      });
      final readings = await client.read(set.commands.single);
      expect(readings.single.value, 0xABCD);
    });

    test('only the other ECU answers: a failure, not a reading', () async {
      final set = oneDid();
      final client = await clientFor(set, {'224801': '$stranger\r>'});
      await expectLater(
          client.read(set.commands.single),
          throwsA(isA<CommandFailure>().having(
              (f) => f.cause,
              'cause',
              isA<FormatException>()
                  .having((e) => e.message, 'message', contains('7EC'))
                  .having((e) => e.message, 'message', contains('7E8')))));

      final failures = <CommandFailure>[];
      expect(await client.readAll(onFailure: failures.add), isEmpty);
      expect(failures, hasLength(1));
    });

    test('without a rax every frame still counts, as before', () async {
      final set = oneDid(rax: null);
      final client = await clientFor(set, {'224801': '$wanted\r$stranger\r>'});
      final readings = await client.read(set.commands.single);
      // Nothing says which ECU was meant; the last complete answer is used.
      expect(readings.single.value, 0x5678);
    });
  });

  group('BMW extended addressing: reply id and tester address', () {
    final set = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v03.json').readAsStringSync());
    // The SME's SOC answer as on the car (captures/bmw_sme_2026-11-08.txt).
    const sme = '607 F1 10 09 62 DD BC 03 20\r'
        '607 F1 21 03 0C 00 F6 FF FF';

    test('frames of another ECU and for another tester are left out', () async {
      final client = await clientFor(set, {
        '22DDBC': '$sme\r'
            '612 F1 05 62 DD BC 00 00 FF\r' // the DME, same DID
            '607 F4 05 62 DD BC 00 00 FF\r>', // the SME, to another tester
      });
      final readings = await client.read(commandOf(set, 'HVBAT_SOC'));
      final soc = readings.firstWhere((r) => r.signal.id == 'HVBAT_SOC');
      expect(soc.value, closeTo(80.0, 1e-9));
    });

    test('an answer addressed to another tester is not ours', () async {
      // The whole SOC answer, but sent to tester F4: decodable, not ours.
      final client = await clientFor(
          set, {'22DDBC': '${sme.replaceAll('607 F1', '607 F4')}\r>'});
      await expectLater(
          client.read(commandOf(set, 'HVBAT_SOC')),
          throwsA(isA<CommandFailure>()
              .having((f) => f.cause, 'cause', isA<FormatException>())));
    });
  });

  group('DID sweep', () {
    test('another ECU\'s answer is not a hit for the ECU being swept',
        () async {
      final source = ReplaySource({
        '22DD01': '612 F1 05 62 DD 01 99 99 FF\r>',
        '22DD02': '612 F1 05 62 DD 02 99 99 FF\r'
            '607 F1 05 62 DD 02 12 34 FF\r>',
      });
      await source.connect();
      final scanner = UdsScanner(
        source: source,
        requestHeader: '6F1',
        responseFilter: '607',
        extendedAddress: 0x07,
      );
      final results = <DidScanResult>[];
      final hits = await scanner.sweep(
          startDid: 0xDD01, endDid: 0xDD02, onResult: results.add);
      expect(results.first.status, DidStatus.noData);
      expect(hits.single.didHex, 'DD02');
      expect(hits.single.data, [0x12, 0x34]);
    });
  });
}
