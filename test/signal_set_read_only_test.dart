/// A signal set can ask for reads and nothing else: the loader
/// (Command.fromJson), the schema, every bundled set, the request builder,
/// the DoIP transport and the OBDb import tool.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/protocol/doip.dart';
import 'package:obd_battery_diagnostics/protocol/uds.dart';
import 'package:obd_battery_diagnostics/transport/doip_source.dart';
import 'package:obd_battery_diagnostics/transport/elm327_protocol.dart';
import 'package:obd_battery_diagnostics/transport/read_only_guard.dart';
import 'package:test/test.dart';

/// A one-command signal set around [command].
SignalSet _setWith(Map<String, dynamic> command) => SignalSet.parse(jsonEncode({
      'vehicle': 'Test',
      'protocol': {'canFormat': '11bit'},
      'commands': [
        {
          'signals': [
            {
              'id': 'X',
              'name': 'x',
              'fmt': {'len': 8}
            }
          ],
          ...command,
        }
      ],
    }));

Matcher _formatError(String saying) => throwsA(isA<FormatException>()
    .having((e) => e.message, 'message', contains(saying)));

List<File> _bundledSets() => Directory('signalsets')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) =>
        f.path.endsWith('.json') && !f.path.endsWith('signalset.schema.json'))
    .toList()
  ..sort((a, b) => a.path.compareTo(b.path));

void main() {
  group('Command.fromJson', () {
    test('read services load', () {
      for (final cmd in [
        {'22': 'DDBC'},
        {'22': 'ddbc'},
        {'22': 'F190F18CF187'},
        {'19': '02FF'},
        {'01': '0C'},
      ]) {
        final c =
            _setWith({'hdr': '7E4', 'rax': '7EC', 'cmd': cmd}).commands.single;
        expect('${c.service}${c.payload}',
            '${cmd.keys.single}${cmd.values.single}');
      }
    });

    test('any other service is refused', () {
      for (final cmd in [
        {'2E': 'F19000'}, // WriteDataByIdentifier
        {'2e': 'F19000'},
        {'14': 'FFFFFF'}, // ClearDiagnosticInformation
        {'11': '01'}, // ECUReset
        {'04': ''}, // J1979 clear fault codes
        {'31': '01FF00'}, // RoutineControl
        {'27': '01'}, // SecurityAccess
        {'10': '03'}, // DiagnosticSessionControl
        {'3E': '00'}, // TesterPresent
        {'2F': '123403'},
        {'03': ''},
        {'09': '02'},
        // Not a service byte at all.
        {'': 'F190'},
        {'2': '2F190'},
        {'222': 'F190'},
        {'22F190': ''},
        {' 22': 'F190'},
        {'22 ': 'F190'},
        {'+1': '0C'},
        {'22\r14': 'FFFFFF'},
        {'0x22': 'F190'},
      ]) {
        expect(() => _setWith({'hdr': '7E4', 'cmd': cmd}),
            _formatError('not a read service'),
            reason: '$cmd');
      }
    });

    test('exactly one request per command', () {
      expect(
          () => _setWith({
                'cmd': {'22': 'F190', '2E': 'F19000'}
              }),
          throwsFormatException);
      expect(
          () => _setWith({'cmd': <String, dynamic>{}}), throwsFormatException);
    });

    test('the payload is whole hex bytes, one frame at most', () {
      for (final payload in [
        'DDB',
        'DDBG',
        'DD BC',
        'F190\r14FFFFFF',
        'F190\n',
        'F190F18CF187F1', // 8 bytes with the service
      ]) {
        expect(
            () => _setWith({
                  'cmd': {'22': payload}
                }),
            _formatError('payload'),
            reason: payload);
      }
    });

    test('hdr and rax are 3 or 8 hex digits', () {
      for (final ok in ['7E4', '7e4', '6F1', '18DA07F1', '18db33f1']) {
        for (final key in ['hdr', 'rax']) {
          final c = _setWith({
            key: ok,
            'cmd': {'22': 'F190'}
          }).commands.single;
          expect(key == 'hdr' ? c.hdr : c.rax, ok);
        }
      }
      for (final bad in [
        '',
        '7E',
        '7E4 ',
        ' 7E4',
        '7E44',
        '18DA07F',
        '18DA07F1A',
        'GGG',
        '7E4\rATPP2CSV01',
        '7E4\r',
        '7E4\n',
        '7E4ATWS',
        '7E4\rATSD01',
      ]) {
        for (final key in ['hdr', 'rax']) {
          expect(
              () => _setWith({
                    key: bad,
                    'cmd': {'22': 'F190'}
                  }),
              _formatError('$key "'),
              reason: '$key=${jsonEncode(bad)}');
        }
      }
    });

    test('eax is 2 hex digits', () {
      for (final ok in ['07', '12', '3A', '3a']) {
        expect(
            _setWith({
              'hdr': '6F1',
              'eax': ok,
              'cmd': {'22': 'DDBC'}
            }).commands.single.eax,
            ok);
      }
      for (final bad in [
        '',
        '7',
        '007',
        'ZZ',
        '07\r',
        '07\rATPP2CSV01',
        '0x'
      ]) {
        expect(
            () => _setWith({
                  'hdr': '6F1',
                  'eax': bad,
                  'cmd': {'22': 'DDBC'}
                }),
            _formatError('eax "'),
            reason: jsonEncode(bad));
      }
    });

    test('no 4-byte request under extended addressing', () {
      // The guard would refuse it on every poll; say so when the set loads.
      expect(
          () => _setWith({
                'hdr': '6F1',
                'eax': '07',
                'cmd': {'19': '08FF01'}
              }),
          _formatError('4-byte request'));
      expect(
          _setWith({
            'hdr': '7E0',
            'cmd': {'19': '08FF01'}
          }).commands,
          hasLength(1));
    });
  });

  group('every bundled signal set', () {
    final files = _bundledSets();
    final schema =
        jsonDecode(File('signalsets/signalset.schema.json').readAsStringSync())
            as Map<String, dynamic>;
    final commandSchema = (schema['properties']['commands']['items']
        ['properties'] as Map<String, dynamic>);

    test('is found, and the catalogue points at bundled files', () {
      expect(files.length, greaterThanOrEqualTo(8));
      final paths = {for (final f in files) f.path.replaceAll(r'\', '/')};
      for (final v in SignalSetRepository.catalogue) {
        expect(paths, contains(v.assetPath));
      }
    });

    test('the schema allows the read services and plain hex addressing only',
        () {
      final services = (commandSchema['cmd']['propertyNames']['enum'] as List)
          .cast<String>();
      expect({for (final s in services) int.parse(s, radix: 16)}, readServices);
      for (final key in ['hdr', 'rax', 'eax']) {
        expect(commandSchema[key]['pattern'], isA<String>(), reason: key);
      }
      expect(commandSchema['cmd']['additionalProperties']['pattern'],
          isA<String>());
    });

    for (final file in files) {
      test('${file.path} loads: reads only, addressing well-formed', () {
        final set = SignalSet.parse(file.readAsStringSync());
        expect(set.commands, isNotEmpty);
        final hdr = RegExp(commandSchema['hdr']['pattern'] as String);
        final rax = RegExp(commandSchema['rax']['pattern'] as String);
        final eax = RegExp(commandSchema['eax']['pattern'] as String);
        final payload = RegExp(
            commandSchema['cmd']['additionalProperties']['pattern'] as String);
        final services =
            (commandSchema['cmd']['propertyNames']['enum'] as List).toSet();
        for (final c in set.commands) {
          final why = '${c.hdr} ${c.service}${c.payload}';
          // As the loader sees it, as the schema says it, as the guard on
          // the way to the adapter will judge it.
          expect(const ['22', '19', '01'], contains(c.service), reason: why);
          expect(services, contains(c.service), reason: why);
          expect(c.payload, matches(payload), reason: why);
          if (c.hdr != null) expect(c.hdr, matches(hdr), reason: why);
          if (c.rax != null) expect(c.rax, matches(rax), reason: why);
          if (c.eax != null) expect(c.eax, matches(eax), reason: why);
          expect(
              ReadOnlyGuard.refusal(requestLine(c.requestBytes()),
                  extendedAddressing: c.eax != null),
              isNull,
              reason: why);
          for (final at in [
            if (c.hdr != null) setHeaderCommand(c.hdr!),
            if (c.rax != null) setReceiveFilterCommand(c.rax!),
            if (c.eax != null)
              ...extendedAddressingCommands(
                  hdr: c.hdr!, target: int.parse(c.eax!, radix: 16)),
          ]) {
            expect(ReadOnlyGuard.refusal(at), isNull, reason: at);
          }
        }
      });
    }
  });

  group('request builder (protocol/uds.dart)', () {
    test('builds reads', () {
      expect(buildRequest(0x22, [0xDD, 0xBC]), [0x22, 0xDD, 0xBC]);
      expect(buildRequest(0x19, [0x02, 0xFF]), [0x19, 0x02, 0xFF]);
      expect(buildRequest(0x01, [0x0C]), [0x01, 0x0C]);
    });

    test('builds nothing else, session control included', () {
      for (final service in [
        0x10,
        0x11,
        0x14,
        0x27,
        0x2E,
        0x2F,
        0x31,
        0x3E,
        0x04
      ]) {
        expect(() => buildRequest(service, [0x01]), throwsArgumentError,
            reason: service.toRadixString(16));
      }
    });
  });

  group('DoIP transport', () {
    test('sends reads and refuses everything else before the socket', () async {
      final socket = _Gateway();
      final source = DoipSource(socket: socket);
      await source.connect();
      final afterConnect = socket.diagnostic.length;

      for (final request in [
        [0x10, 0x03],
        [0x2E, 0xF1, 0x90, 0x00],
        [0x14, 0xFF, 0xFF, 0xFF],
        [0x11, 0x01],
        [0x31, 0x01, 0xFF, 0x00],
        [0x27, 0x01],
        [0x04],
        <int>[],
      ]) {
        await expectLater(
            source.request(0x0607, request), throwsA(isA<ReadOnlyViolation>()),
            reason: '$request');
      }
      expect(socket.diagnostic, hasLength(afterConnect));

      expect(await source.request(0x0607, [0x22, 0xDD, 0xBC]),
          [0x62, 0xDD, 0xBC, 0x03, 0x20]);
      expect(socket.diagnostic.last, [0x22, 0xDD, 0xBC]);
      await source.disconnect();
    });
  });

  group('OBDb import tool', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('obdb_import_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<ProcessResult> import(Map<String, String> cmd) async {
      final repo = Directory('${dir.path}/repo/signalsets/v3')
        ..createSync(recursive: true);
      File('${repo.path}/default.json').writeAsStringSync(jsonEncode({
        'commands': [
          {
            'hdr': '7E4',
            'rax': '7EC',
            'cmd': cmd,
            'signals': [
              {
                'id': 'TEST_SOC',
                'name': 'Charge',
                'fmt': {'len': 8, 'unit': 'percent'}
              }
            ],
          }
        ]
      }));
      final map = File('${dir.path}/test.map.json')
        ..writeAsStringSync(jsonEncode({
          'vehicle': 'Test',
          'description': 'test',
          'confidence': 'test',
          'defaultSource': 'OBDb/Test',
          'sources': {
            'OBDb/Test': {'commit': '0123456789abcdef', 'date': '2026-12-08'}
          },
          'protocol': {'canFormat': '11bit', 'obdProtocol': 6},
          'output': '${dir.path}/out.json',
          'signals': [
            {'obdb': 'TEST_SOC', 'group': 'summary', 'id': 'HVBAT_SOC'}
          ],
        }));
      return Process.run('python3', [
        'tools/obdb-import/import_obdb.py',
        map.path,
        '--repo',
        'OBDb/Test=${dir.path}/repo',
      ]);
    }

    final hasPython = () {
      try {
        return Process.runSync('python3', ['--version']).exitCode == 0;
      } on ProcessException {
        return false;
      }
    }();

    test('imports a read', () async {
      final result = await import({'22': '4801'});
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final set =
          SignalSet.parse(File('${dir.path}/out.json').readAsStringSync());
      expect(set.commands.single.service, '22');
      expect(set.signalsById.keys, ['HVBAT_SOC']);
    }, skip: hasPython ? null : 'python3 not available');

    test('refuses to emit anything that is not a read', () async {
      for (final cmd in [
        {'2E': '4801'},
        {'14': 'FFFFFF'},
        {'31': '01FF00'},
        {'10': '03'},
        {'04': ''},
      ]) {
        final result = await import(cmd);
        expect(result.exitCode, isNot(0), reason: '$cmd');
        expect('${result.stderr}', contains('read-only'), reason: '$cmd');
        expect(File('${dir.path}/out.json').existsSync(), isFalse,
            reason: '$cmd');
      }
    }, skip: hasPython ? null : 'python3 not available');
  });
}

/// A DoIP gateway that answers routing activation and any 22 read, and
/// remembers the diagnostic requests it was sent.
class _Gateway implements DoipSocket {
  final _in = StreamController<List<int>>();
  final _buf = <int>[];
  final diagnostic = <List<int>>[];

  @override
  Future<void> connect(String host, int port, {Duration? timeout}) async {}
  @override
  Stream<List<int>> get inbound => _in.stream;
  @override
  Future<void> close() async {}

  @override
  void add(List<int> bytes) {
    _buf.addAll(bytes);
    for (var res = decodeOne(_buf); res != null; res = decodeOne(_buf)) {
      _buf.removeRange(0, res.consumed);
      final m = res.message;
      if (m.payloadType == DoipPayloadType.routingActivationRequest) {
        _emit(DoipMessage(DoipPayloadType.routingActivationResponse,
                Uint8List.fromList([m.payload[0], m.payload[1], 0, 0x10, 0x10]))
            .encode());
      } else if (m.payloadType == DoipPayloadType.diagnosticMessage) {
        final dm = parseDiagnosticMessage(m.payload);
        diagnostic.add(dm.uds);
        _emit(diagnosticMessage(
            dm.target, dm.source, [0x62, dm.uds[1], dm.uds[2], 0x03, 0x20]));
      }
    }
  }

  void _emit(Uint8List frame) => scheduleMicrotask(() => _in.add(frame));
}
