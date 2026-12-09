/// The read-only rule in code (lib/transport/read_only_guard.dart): what may
/// reach the adapter and what is refused, that nothing the app itself sends
/// is refused, and that the controller puts every connection behind it.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/capture_store.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/protocol/uds.dart';
import 'package:obd_battery_diagnostics/tools/signal_check.dart';
import 'package:obd_battery_diagnostics/tools/uds_scanner.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/elm327_protocol.dart';
import 'package:obd_battery_diagnostics/transport/read_only_guard.dart';
import 'package:obd_battery_diagnostics/transport/recording_source.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';
import 'package:obd_battery_diagnostics/ui/scanner_screen.dart';
import 'package:obd_battery_diagnostics/ui/terminal_screen.dart';
import 'package:provider/provider.dart';

const _readsOnly = 'Not sent: this app only sends read requests (22, 19, 01)';

/// Commands that go through, as typed.
const _allowed = <String>[
  // Read requests: ReadDataByIdentifier, ReadDTCInformation, J1979 mode 01.
  '22DDBC',
  '22F190',
  '22 DD BC',
  '22ddbc',
  '22 dd bc',
  '22F190F18C',
  '22F190F18CF187', // 7 bytes: the most one frame carries
  '1902FF',
  '19 02 ff',
  '1906123456FF',
  '0100',
  '010C',
  '01 0c',
  '0142',
  // Adapter set-up the app and the terminal send.
  'ATZ',
  'ATD',
  'ATE0',
  'ATL0',
  'ATS0',
  'ATH1',
  'ATSP0',
  'ATSP6',
  'ATSP7',
  'ATSPA6',
  'ATAT0',
  'ATAT1',
  'ATSTFF',
  'ATST80',
  'ATST40',
  'ATST32',
  'ATI',
  'AT@1',
  'ATRV',
  'ATDPN',
  'ATDP',
  'ATSH7E4',
  'ATSH6F1',
  'ATSH18DA07F1',
  'AT SH 7E4',
  'at sh 7e4',
  'atsh7e4',
  'ATCRA',
  'ATCRA607',
  'ATCRA18DAF107',
  // BMW extended addressing: flow-control Set Data is not Save Data.
  'ATCAF1',
  'ATCEA',
  'ATCEA07',
  'ATFCSH6F1',
  'ATFCSD07300000',
  'atfcsd07300000',
  'AT FC SD 07 30 00 00',
  'ATFCSD300000',
  'ATFCSD30000A',
  'ATFCSD12300000',
  'ATFCSD3A300000',
  'ATFCSM1',
  'ATFCSM0',
];

/// Commands that are refused, with the message the user sees.
const _refused = <String, String>{
  // Writes, resets, routines, security access, sessions, other J1979 modes.
  '2EF19000': _readsOnly, // WriteDataByIdentifier
  '2E F1 90 00': _readsOnly,
  '2ef19000': _readsOnly,
  '14FFFFFF': _readsOnly, // ClearDiagnosticInformation
  '1101': _readsOnly, // ECUReset
  '04': _readsOnly, // J1979 clear fault codes
  '3101FF00': _readsOnly, // RoutineControl
  '2701': _readsOnly, // SecurityAccess
  '2702DEADBEEF': _readsOnly,
  '1003': _readsOnly, // DiagnosticSessionControl
  '1002': _readsOnly,
  '3E00': _readsOnly, // TesterPresent
  '2F123403': _readsOnly, // InputOutputControl
  '3D': _readsOnly, // WriteMemoryByAddress
  '34': _readsOnly, // RequestDownload
  '28': _readsOnly, // CommunicationControl
  '85': _readsOnly, // ControlDTCSetting
  '03': _readsOnly, // other J1979 modes are not on the list either
  '0902': _readsOnly,
  '0202': _readsOnly, // a hand-built frame, first byte is not a service
  // More than one frame's worth: some adapters send 8 typed bytes as they
  // are, and then the first byte is the length, not the service.
  '0104000000000000': 'Not sent: a request is at most 7 bytes',
  '22F190F18CF187F1': 'Not sent: a request is at most 7 bytes',
  // A second command behind the first.
  'ATSH7E4\rATPP2CSV01': _oneCommand,
  'ATSH7E4\r\nATPP2CSV01': _oneCommand,
  '22F190\r14FFFFFF': _oneCommand,
  '22F190\n04': _oneCommand,
  '22F190\r': _oneCommand,
  '\r': _oneCommand,
  '22F190\t': _oneCommand,
  '22F190\x00': _oneCommand,
  '22F190\x1B': _oneCommand,
  '22F19\u00A0': _oneCommand,
  // Not a command at all.
  '': _notACommand,
  ' ': _notACommand,
  '2': _notACommand,
  '22F': _notACommand, // odd number of digits
  '22F19G': _notACommand,
  '22F190;04': _notACommand,
  'AT': _notACommand,
  'ATSH7E4;ATPP': _notACommand,
  'ATSH 7E4,04': _notACommand,
  'AT@3ABCDEFGHIJKL': _notACommand, // stores a device identifier for good
  'STPX H:7E0, D:1101': _notACommand, // OBDLink: send any frame
  'STPXH:7E0,D:1101': _notACommand,
  'STSBR 9600': _notACommand,
  'STWBR9600': _notACommand,
  'STSLCS': _notACommand,
  'VTI': _notACommand,
  'hello': _notACommand,
  // Adapter commands that write its stored settings or change the link.
  'ATPP2CSV01': _blocked,
  'ATPP2CON': _blocked,
  'ATPPFFOFF': _blocked,
  'ATPPS': _blocked,
  'AT PP 2C SV 01': _blocked,
  'at pp 2c sv 01': _blocked,
  'ATWS': _blocked,
  'atws': _blocked,
  'A T W S': _blocked,
  'ATBRD23': _blocked,
  'ATBRT0F': _blocked,
  'ATSD01': _blocked,
  'AT SD 01': _blocked,
  'atsd01': _blocked,
  'ATCV1250': _blocked,
  'ATCV0000': _blocked,
  'ATLP': _blocked,
  // Bytes the adapter would then send by itself.
  'ATWM8110F114': _blocked,
  // Raw frames: after this "0104" would be service 04.
  'ATCAF0': _blocked,
  'AT CAF 0': _blocked,
  'ATFCSD021101': _flowControl, // "flow control" that is an ECU reset
  'ATFCSD0414FFFFFF': _flowControl,
  'ATFCSD0104': _flowControl,
  'ATFCSD043101FF00': _flowControl,
  'ATFCSD0330AB07': _flowControl,
  'ATFCSD3100': _flowControl,
  'ATFCSD': _flowControl,
};

const _oneCommand =
    'Not sent: one command per line, letters, digits and spaces only';
const _notACommand = 'Not sent: not a hex request or an adapter (AT) command';
const _blocked = 'Not sent: this adapter command is blocked (it changes '
    'stored adapter settings or how requests are framed)';
const _flowControl = 'Not sent: flow-control data must be 30 xx xx, or an '
    'address byte followed by 30 00 00';

/// Fails the test when the guard refuses something.
ReadOnlyGuard _strict(DataSource inner) => ReadOnlyGuard(inner,
    onRefused: (r) => fail('refused: ${r.command} (${r.message})'));

/// Answers nothing useful, remembers everything.
class _Silent extends ReplaySource {
  _Silent() : super(const {});
  @override
  Future<String> send(String command, {Duration? timeout}) async {
    await super.send(command, timeout: timeout);
    return command.toUpperCase().startsWith('AT') ? 'OK\r>' : 'NO DATA\r>';
  }
}

class _Repo implements SignalSetRepository {
  final SignalSet set;
  _Repo(this.set);
  @override
  Future<SignalSet> load(VehicleEntry entry) async => set;
}

SignalSet _load(String path) => SignalSet.parse(File(path).readAsStringSync());

List<File> _bundledSets() => Directory('signalsets')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) =>
        f.path.endsWith('.json') && !f.path.endsWith('signalset.schema.json'))
    .toList()
  ..sort((a, b) => a.path.compareTo(b.path));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('what the guard lets through', () {
    for (final command in _allowed) {
      test('sent: ${ReadOnlyGuard.printable(command)}', () async {
        expect(ReadOnlyGuard.refusal(command), isNull);
        final inner = ReplaySource(const {});
        final guard = _strict(inner);
        // Known addressing: normal.
        await guard.send('ATZ');
        expect(await guard.send(command), isNotEmpty);
        // Passed on exactly as given.
        expect(inner.sentLog, ['ATZ', command]);
      });
    }

    _refused.forEach((command, message) {
      test('refused: "${ReadOnlyGuard.printable(command)}"', () async {
        expect(ReadOnlyGuard.refusal(command), message);
        final inner = ReplaySource(const {});
        final noted = <ReadOnlyViolation>[];
        final guard = ReadOnlyGuard(inner, onRefused: noted.add);
        await guard.send('ATZ');
        await expectLater(
            guard.send(command),
            throwsA(isA<ReadOnlyViolation>()
                .having((e) => e.message, 'message', message)
                .having((e) => '$e', 'toString', message)));
        // Nothing reached the adapter, and the refusal was reported once.
        expect(inner.sentLog, ['ATZ']);
        expect(noted.single.message, message);
        expect(noted.single.command, isNot(contains(RegExp(r'[\r\n]'))));
      });
    });

    test('the two tables do not overlap', () {
      expect(_allowed.toSet().intersection(_refused.keys.toSet()), isEmpty);
    });

    test('every service byte except 22, 19 and 01 is refused', () {
      for (var service = 0; service <= 0xFF; service++) {
        final hex = service.toRadixString(16).padLeft(2, '0');
        final allowed = const {0x22, 0x19, 0x01}.contains(service);
        expect(readServices.contains(service), allowed);
        for (final request in [hex, '${hex}00', '${hex.toUpperCase()}F190']) {
          expect(ReadOnlyGuard.refusal(request), allowed ? isNull : _readsOnly,
              reason: request);
        }
      }
    });

    test('a blocked adapter command is blocked at the start only', () {
      for (final blocked in ReadOnlyGuard.blockedAdapterCommands) {
        expect(ReadOnlyGuard.refusal('AT$blocked'), _blocked, reason: blocked);
        expect(
            ReadOnlyGuard.refusal('AT ${blocked.toLowerCase()} 01'), _blocked,
            reason: blocked);
      }
      // "SD" inside another command is not Save Data.
      expect(ReadOnlyGuard.refusal('ATFCSD07300000'), isNull);
      expect(ReadOnlyGuard.refusal('ATFCSD300000'), isNull);
    });

    test('a failing note does not let the command through or hide the refusal',
        () async {
      final inner = ReplaySource(const {});
      final guard =
          ReadOnlyGuard(inner, onRefused: (_) => throw StateError('disk'));
      await expectLater(
          guard.send('14FFFFFF'), throwsA(isA<ReadOnlyViolation>()));
      expect(inner.sentLog, isEmpty);
    });

    test('control characters are shown, not passed on, in what is reported',
        () {
      expect(ReadOnlyGuard.printable('ATSH7E4\rATPP2CSV01\n\x00'),
          r'ATSH7E4\rATPP2CSV01\n\u{0}');
      expect(ReadOnlyGuard.printable('2E${'00' * 60}'), '2E${'00' * 39}...');
    });

    test('identity and connection state are the inner source\'s', () async {
      final inner = ReplaySource(const {});
      final guard = ReadOnlyGuard(inner);
      expect(guard.name, 'ReplaySource');
      expect(guard.isConnected, isFalse);
      await guard.connect();
      expect(inner.isConnected, isTrue);
      expect(guard.isConnected, isTrue);
      await guard.disconnect();
      expect(inner.isConnected, isFalse);
    });
  });

  group('4-byte requests under extended addressing', () {
    // 6F1: <address> <length> <request>. With address 01..07 a control unit
    // with normal addressing reads <length> as the service, and 04 is "clear
    // fault codes".
    const fourBytes = '1908FF01';
    const refusedBecauseExtended = 'Not sent: a 4-byte request is not sent '
        'while extended addressing is on or unknown (ATCEA turns it off)';

    test('refused until the adapter is known to be in normal addressing',
        () async {
      final inner = ReplaySource(const {});
      final guard = ReadOnlyGuard(inner);
      await expectLater(
          guard.send(fourBytes),
          throwsA(isA<ReadOnlyViolation>()
              .having((e) => e.message, 'message', refusedBecauseExtended)));
      await guard.send('22DDBC'); // other lengths are fine either way
      await guard.send('ATZ');
      await guard.send(fourBytes);
      expect(inner.sentLog, ['22DDBC', 'ATZ', fourBytes]);
    });

    test('refused after ATCEA xx, allowed again after ATCEA / ATD / ATZ',
        () async {
      for (final off in ['ATCEA', 'at cea', 'ATD', 'ATZ']) {
        final inner = ReplaySource(const {});
        final guard = ReadOnlyGuard(inner);
        await guard.send('ATZ');
        for (final c in extendedAddressingCommands(hdr: '6F1', target: 0x07)) {
          await guard.send(c);
        }
        await guard.send('22DDBC');
        await expectLater(
            guard.send(fourBytes), throwsA(isA<ReadOnlyViolation>()));
        await expectLater(
            guard.send('01 0C 0D 05'), throwsA(isA<ReadOnlyViolation>()));
        await guard.send(off);
        await guard.send(fourBytes);
        expect(inner.sentLog.last, fourBytes);
        expect(inner.sentLog, isNot(contains('01 0C 0D 05')));
      }
    });

    test('stays on when the command that would clear it fails', () async {
      final guard = ReadOnlyGuard(_FailsOn('ATCEA'));
      await guard.send('ATZ');
      await guard.send('ATCEA07');
      await expectLater(guard.send('ATCEA'), throwsStateError);
      await expectLater(
          guard.send(fourBytes), throwsA(isA<ReadOnlyViolation>()));
    });

    test('on as soon as ATCEA xx is tried, even if its reply is lost',
        () async {
      final guard = ReadOnlyGuard(_FailsOn('ATCEA07'));
      await guard.send('ATZ');
      await expectLater(guard.send('ATCEA07'), throwsStateError);
      await expectLater(
          guard.send(fourBytes), throwsA(isA<ReadOnlyViolation>()));
    });
  });

  group('nothing the app itself sends is refused', () {
    test('adapter set-up for every protocol and addressing mode', () async {
      final inner = _Silent();
      final guard = _strict(inner);
      for (final protocol in [0, 6, 7, 8, 9]) {
        for (final c in initCommands(obdProtocol: protocol)) {
          await guard.send(c);
        }
      }
      for (var target = 0; target <= 0xFF; target++) {
        for (final c
            in extendedAddressingCommands(hdr: '6F1', target: target)) {
          await guard.send(c);
        }
      }
      for (final c in [
        ...normalAddressingCommands,
        clearReceiveFilterCommand,
        setHeaderCommand('6F1'),
        setHeaderCommand('18DA07F1'),
        setReceiveFilterCommand('607'),
        setReceiveFilterCommand('18DAF107'),
        ...SignalCheck.adapterQueries,
      ]) {
        await guard.send(c);
      }
      expect(inner.sentLog, isNotEmpty);
    });

    for (final file in _bundledSets()) {
      test('${file.path}: full poll, drive timing, signal check', () async {
        final set = _load(file.path);
        final inner = _Silent();
        final guard = _strict(inner);
        await guard.connect();

        final client = DiagnosticsClient(guard, set);
        await client.initialize();
        await client.readAll();
        // Drive mode's shorter reply waits (ATST80, ATST40 and back).
        client.fastTiming = true;
        for (final command in set.commands) {
          for (var i = 0; i < 4; i++) {
            try {
              await client.read(command);
            } on CommandFailure {
              // The adapter is silent here; only what was sent matters.
            }
          }
        }
        await SignalCheck.adapterInfo(guard);
        await SignalCheck.run(guard, set);

        // Every request of the set went out, and only reads did.
        final requests =
            inner.sentLog.where((c) => !c.startsWith('AT')).toSet();
        expect(requests, {
          for (final c in set.commands) '${c.service}${c.payload}'.toUpperCase()
        });
        for (final r in requests) {
          expect(r, matches(RegExp(r'^(22|19|01)[0-9A-F]*$')));
        }
        expect(inner.sentLog, contains('ATZ'));
        if (set.commands.any((c) => c.eax != null)) {
          expect(inner.sentLog, containsAll(['ATST40', 'ATST80', 'ATSTFF']));
          expect(
              inner.sentLog.where((c) => c.startsWith('ATFCSD')), isNotEmpty);
        }
      });
    }

    test('a DID sweep, normal and extended addressing', () async {
      for (final eax in [null, 0x07]) {
        final inner = _Silent();
        final guard = _strict(inner);
        await UdsScanner(
          source: guard,
          requestHeader: eax == null ? '18DA07F1' : '6F1',
          responseFilter: eax == null ? '18DAF107' : '607',
          extendedAddress: eax,
          is29Bit: eax == null,
        ).sweep(startDid: 0xDD00, endDid: 0xDD0F);
        expect(inner.sentLog.where((c) => c.startsWith('22')), hasLength(16));
      }
    });

    test('the demo cars still read through the guard', () async {
      for (final (source, path, id) in <(DataSource, String, String)>[
        (
          SimulatedBmwSource(),
          'signalsets/BMW-330e-2018/v03.json',
          'HVBAT_SOC'
        ),
        (
          SimulatedLyriqSource(),
          'signalsets/Cadillac-Lyriq-2025/v03.json',
          'HVBAT_CURRENT'
        ),
      ]) {
        final guard = _strict(source);
        await guard.connect();
        final client = DiagnosticsClient(guard, _load(path));
        await client.initialize();
        expect((await client.readAll())[id], isNotNull, reason: path);
      }
    });
  });

  group('the controller puts every connection behind the guard', () {
    final set = _load('signalsets/Ford-F-150-Hybrid-2021/v01.json');
    final hybrid = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'Ford-F-150-Hybrid-2021');
    late Directory dir;
    late AppController controller;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('read_only_test');
      controller = AppController(
          repository: _Repo(set), captureStore: CaptureStore.inDirectory(dir));
      // One poll at connect, then none: the tests below do the talking.
      controller.pollInterval = const Duration(hours: 1);
    });
    tearDown(() {
      controller.dispose();
      dir.deleteSync(recursive: true);
    });

    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 100));

    test('a recorded session: refused, not sent, noted in the capture',
        () async {
      final truck = _Silent();
      await controller.connectWithSource(truck, hybrid);
      await settle();
      expect(controller.activeSource, isA<ReadOnlyGuard>());
      final sentByThePoll = truck.sentLog.length;
      expect(sentByThePoll, greaterThan(set.commands.length));

      for (final command in [
        '14FFFFFF',
        '04',
        '2EF19000',
        'ATWS',
        'ATSH7E4\rATPP2CSV01',
      ]) {
        await expectLater(controller.activeSource!.send(command),
            throwsA(isA<ReadOnlyViolation>()),
            reason: ReadOnlyGuard.printable(command));
        await expectLater(controller.withAdapter((s) => s.send(command)),
            throwsA(isA<ReadOnlyViolation>()));
      }
      expect(truck.sentLog, hasLength(sentByThePoll));
      // The guard is not in the way of what is allowed.
      await controller.withAdapter((s) => s.send('ATRV'));
      expect(truck.sentLog.last, 'ATRV');

      await controller.disconnect();
      final text = dir
          .listSync()
          .whereType<File>()
          .singleWhere((f) => f.path.endsWith('_session.txt'))
          .readAsStringSync();
      for (final shown in [
        '14FFFFFF',
        '04',
        '2EF19000',
        'ATWS',
        r'ATSH7E4\rATPP2CSV01',
      ]) {
        expect(
            RegExp(
                    '^# \\d\\d:\\d\\d:\\d\\d\\.\\d\\d\\d not sent \\(read-only '
                    'rule\\): ${RegExp.escape(shown)}\$',
                    multiLine: true)
                .allMatches(text),
            hasLength(2),
            reason: shown);
      }
      // A note, not an exchange: the refused commands are not in the replay.
      final exchanges = Recording.parse(text);
      expect(exchanges.map((e) => e.command), contains('ATRV'));
      for (final e in exchanges) {
        expect(ReadOnlyGuard.refusal(e.command), isNull, reason: e.command);
      }
    });

    test('a demo session is guarded too', () async {
      final bmw = SignalSetRepository.catalogue
          .firstWhere((v) => v.id == 'BMW-330e-2018');
      final demo = AppController(
          repository: _Repo(_load('signalsets/BMW-330e-2018/v03.json')));
      demo.pollInterval = const Duration(hours: 1);
      await demo.connectWithSource(SimulatedBmwSource(), bmw, demo: true);
      await settle();
      expect(demo.latest['HVBAT_SOC'], isNotNull);
      expect(demo.activeSource, isA<ReadOnlyGuard>());
      await expectLater(
          demo.activeSource!.send('1101'), throwsA(isA<ReadOnlyViolation>()));
      await expectLater(demo.withAdapter((s) => s.send('ATPP2CSV01')),
          throwsA(isA<ReadOnlyViolation>()));
      await demo.disconnect();
      demo.dispose();
    });

    testWidgets('terminal: a refused command says so in one line',
        (tester) async {
      final truck = _Silent();
      await tester.runAsync(() async {
        await controller.connectWithSource(truck, hybrid);
        await settle();
      });
      await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
        value: controller,
        child: const MaterialApp(home: TerminalScreen()),
      ));
      final sentBefore = truck.sentLog.length;

      Future<void> type(String command) async {
        await tester.enterText(find.byType(TextField), command);
        await tester.tap(find.byIcon(Icons.send));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
      }

      await type('14FFFFFF');
      expect(find.text('>>> 14FFFFFF'), findsOneWidget);
      expect(find.text(_readsOnly), findsOneWidget);
      await type('atws');
      expect(find.text(_blocked), findsOneWidget);
      expect(truck.sentLog, hasLength(sentBefore));

      // What is allowed still goes out and shows the adapter's answer.
      await type('ATRV');
      expect(truck.sentLog.sublist(sentBefore), ['ATRV']);
      expect(find.text('OK\r>'.trim()), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.disconnect);
    });

    testWidgets(
        'DID scanner: bad addressing is refused before anything is sent and '
        'does not leave polling paused', (tester) async {
      // No capture store: a finished sweep is then not written to a file,
      // which would need real I/O in the middle of the widget test.
      final controller = AppController(repository: _Repo(set))
        ..pollInterval = const Duration(hours: 1);
      addTearDown(controller.dispose);
      final truck = _Silent();
      await tester.runAsync(() async {
        await controller.connectWithSource(truck, hybrid);
        await settle();
      });
      await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
        value: controller,
        child: const MaterialApp(home: ScannerScreen()),
      ));
      final sentBefore = truck.sentLog.length;

      Future<void> sweep({String? hdr, String? rax, String? eax}) async {
        Future<void> enter(String label, String? text) async {
          if (text == null) return;
          await tester.enterText(find.widgetWithText(TextField, label), text);
        }

        await enter('Tester hdr', hdr);
        await enter('Resp filter', rax);
        await enter('Ext addr', eax);
        await enter('Start DID (hex)', 'F190');
        await enter('End DID (hex)', 'F191');
        final start = find.text('Start sweep');
        await tester.ensureVisible(start);
        await tester.tap(start);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
      }

      // Review bug 3: this used to throw after the adapter was taken.
      await sweep(eax: 'ZZ');
      expect(find.text('Ext addr must be 2 hex digits, or empty.'),
          findsOneWidget);
      expect(controller.adapterHeld, isFalse);

      await sweep(eax: '7');
      expect(find.text('Ext addr must be 2 hex digits, or empty.'),
          findsOneWidget);
      await sweep(eax: '07', hdr: '7E4\rATPP2CSV01');
      expect(
          find.text('Tester hdr must be 3 or 8 hex digits.'), findsOneWidget);
      await sweep(hdr: '6F1', rax: '60');
      expect(find.text('Resp filter must be 3 or 8 hex digits, or empty.'),
          findsOneWidget);
      expect(controller.adapterHeld, isFalse);
      expect(truck.sentLog, hasLength(sentBefore));

      // Valid fields: the sweep runs and gives the adapter back.
      await sweep(hdr: '6F1', rax: '607', eax: '07');
      await tester.pumpAndSettle();
      expect(find.text('Start sweep'), findsOneWidget);
      expect(controller.adapterHeld, isFalse);
      final sent = truck.sentLog.sublist(sentBefore);
      expect(sent, containsAllInOrder(['ATCEA07', 'ATSH6F1', 'ATCRA607']));
      expect(sent.where((c) => !c.startsWith('AT')), ['22F190', '22F191']);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.disconnect);
    });
  });

  group('DID scanner addressing fields', () {
    String? check(String hdr, String rax, String eax) =>
        UdsScanner.addressingError(hdr: hdr, rax: rax, eax: eax);

    test('accepted', () {
      expect(check('6F1', '607', '07'), isNull);
      expect(check('6f1', '', ''), isNull);
      expect(check('18DB33F1', '', ''), isNull);
      expect(check('18DA07F1', '18daf107', ''), isNull);
      expect(check('7E4', '7EC', '3A'), isNull);
    });

    test('refused', () {
      for (final hdr in [
        '',
        '6F',
        '6F1 ',
        '6F12',
        '18DA07F',
        'XYZ',
        '7E4\rATPP2CSV01',
        '7E4\n',
        '7E4ATWS'
      ]) {
        expect(check(hdr, '607', '07'), contains('Tester hdr'), reason: hdr);
      }
      for (final rax in ['60', '6077', 'GGG', '607\r', '607\rATSD01']) {
        expect(check('6F1', rax, '07'), contains('Resp filter'), reason: rax);
      }
      for (final eax in ['7', '007', 'ZZ', '0x7', '07\r', '-7', '07 ']) {
        expect(check('6F1', '607', eax), contains('Ext addr'), reason: eax);
      }
    });
  });
}

/// Throws on one command, passes the rest.
class _FailsOn extends ReplaySource {
  final String command;
  _FailsOn(this.command) : super(const {});
  @override
  Future<String> send(String command, {Duration? timeout}) {
    if (command == this.command) throw StateError('lost');
    return super.send(command, timeout: timeout);
  }
}
