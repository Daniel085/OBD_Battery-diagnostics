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
const _oneCommand =
    'Not sent: one command per line, letters, digits and spaces only';
const _notACommand = 'Not sent: not a hex request or an adapter (AT) command';
const _tooLong = 'Not sent: a request is at most 7 bytes';
const _notAllowed = 'Not sent: this adapter command is not one the app sends '
    '(only its own set-up commands and queries are)';
const _notADiagnosticId = 'Not sent: the header must be a diagnostic id '
    '(6xx, 7xx, 18DAxxF1 or 18DBxxF1)';
const _flowControl = 'Not sent: flow-control data must be 30 00 00, or the '
    'address set with ATCEA followed by 30 00 00';
const _lengthExtended = 'Not sent: only requests of 1, 2, 3, 5 or 6 bytes are '
    'sent while extended addressing is on or unknown (ATCEA answered OK '
    'turns it off)';

/// Commands that go through as typed, the adapter in normal addressing.
const _allowed = <String>[
  // Read requests: ReadDataByIdentifier, ReadDTCInformation, J1979 mode 01.
  '22',
  '22DDBC',
  '22F190',
  '22 DD BC',
  '22ddbc',
  '22 dd bc',
  '22F190F18C',
  '22F190F18CF187', // 7 bytes: the most one frame carries
  '1902FF',
  '19 02 ff',
  '1908FF01',
  '1906123456FF',
  '0100',
  '010C',
  '01 0c',
  '0142',
  '010C0D05',
  // Reset and output format.
  'ATZ',
  'ATE0',
  'ATE1',
  'ATL0',
  'ATL1',
  'ATS0',
  'ATS1',
  'ATH0',
  'ATH1',
  // Protocol: CAN at 500 kbit/s, 11-bit or 29-bit.
  'ATSP6',
  'ATSP7',
  // Timing.
  'ATAT0',
  'ATAT1',
  'ATAT2',
  'ATSTFF',
  'ATST80',
  'ATST40',
  'ATST32',
  'ATST00',
  // Header: diagnostic request ids.
  'ATSH7E4',
  'ATSH6F1',
  'ATSH7DF',
  'ATSH600',
  'ATSH18DA07F1',
  'ATSH18DB33F1',
  'AT SH 7E4',
  'at sh 7e4',
  'atsh7e4',
  'atsh18da07f1',
  // Receive filter.
  'ATCRA',
  'ATCRA607',
  'ATCRA18DAF107',
  // Framing and flow control.
  'ATCAF1',
  'ATCEA',
  'ATCEA07',
  'ATCEA3A',
  'ATFCSH6F1',
  'ATFCSH18DA07F1',
  'ATFCSD300000',
  'AT FC SD 30 00 00',
  'ATFCSM1',
  'ATFCSM0',
  // Queries.
  'ATI',
  'AT@1',
  'AT@2',
  'ATRV',
  'ATDP',
  'ATDPN',
  'ATIGN',
  'ATCS',
  'ATPPS',
];

/// Commands that go through after `ATCEA07` (BMW extended addressing).
const _allowedExtended07 = <String>[
  'ATFCSD07300000', // flow-control Set Data, not Save Data
  'atfcsd07300000',
  'AT FC SD 07 30 00 00',
  'ATFCSD300000',
  '22',
  '0100',
  '22DDBC',
  '22F190F18C',
  '1906123456FF',
];

/// Commands that are refused whatever the adapter's state, with the message
/// the user sees.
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
  '0104000000000000': _tooLong,
  '22F190F18CF187F1': _tooLong,
  // A second command behind the first.
  'ATSH7E4\rATPP2CSV01': _oneCommand,
  'ATSH7E4\r\nATPP2CSV01': _oneCommand,
  '22F190\r14FFFFFF': _oneCommand,
  '22F190\n04': _oneCommand,
  '22F190\r': _oneCommand,
  'ATZ\r': _oneCommand,
  '\r': _oneCommand,
  '22F190\t': _oneCommand,
  '22F190\x00': _oneCommand,
  '22F190\x1B': _oneCommand,
  '22F19 ': _oneCommand,
  // Not a command at all.
  '': _notACommand,
  ' ': _notACommand,
  '2': _notACommand,
  '22F': _notACommand, // odd number of digits
  '22F19G': _notACommand,
  '22F190;04': _notACommand,
  'STPX H:7E0, D:1101': _notACommand, // OBDLink: send any frame
  'STPXH:7E0,D:1101': _notACommand,
  'STSBR 9600': _notACommand,
  'STWBR9600': _notACommand,
  'STSLCS': _notACommand,
  'VTI': _notACommand,
  'hello': _notACommand,
  // Adapter commands that write its stored settings or change the link.
  'ATPP2CSV01': _notAllowed,
  'ATPP2CON': _notAllowed,
  'ATPPFFOFF': _notAllowed,
  'ATPPFFON': _notAllowed,
  'AT PP 2C SV 01': _notAllowed,
  'at pp 2c sv 01': _notAllowed,
  'ATPPS1': _notAllowed,
  'ATWS': _notAllowed,
  'atws': _notAllowed,
  'A T W S': _notAllowed,
  'ATBRD23': _notAllowed,
  'ATBRT0F': _notAllowed,
  'ATSD01': _notAllowed,
  'AT SD 01': _notAllowed,
  'atsd01': _notAllowed,
  'ATCV1250': _notAllowed,
  'ATCV0000': _notAllowed,
  'ATLP': _notAllowed,
  'AT@3ABCDEFGHIJKL': _notAllowed, // stores a device identifier for good
  'AT@3': _notAllowed,
  'AT@': _notAllowed,
  'ATM0': _notAllowed,
  'ATM1': _notAllowed,
  // Bytes the adapter would then send by itself.
  'ATWM8110F114': _notAllowed,
  'ATSW00': _notAllowed,
  'ATRTR': _notAllowed,
  // Raw frames: after this "0104" would be service 04.
  'ATCAF0': _notAllowed,
  'AT CAF 0': _notAllowed,
  'ATCAF': _notAllowed,
  'ATCAF11': _notAllowed,
  'ATV1': _notAllowed,
  // Defaults and other resets: not what the app's set-up uses.
  'ATD': _notAllowed,
  'atd': _notAllowed,
  'ATD0': _notAllowed,
  'ATD1': _notAllowed,
  'ATZZ': _notAllowed,
  'ATZ1': _notAllowed,
  'AT': _notAllowed,
  // Other protocols and baud rates: on the wrong one, the same bytes mean
  // something else, or just disturb the bus.
  'ATSP0': _notAllowed,
  'ATSP00': _notAllowed,
  'ATSP3': _notAllowed,
  'ATSP5': _notAllowed,
  'ATSP8': _notAllowed,
  'ATSP9': _notAllowed,
  'ATSPA': _notAllowed, // J1939
  'ATSPB': _notAllowed, // user-defined CAN
  'ATSPC': _notAllowed,
  'ATSPA6': _notAllowed,
  'ATSP66': _notAllowed,
  'ATTP6': _notAllowed,
  'ATTPB': _notAllowed,
  'ATTPA': _notAllowed,
  'ATPBE001': _notAllowed, // protocol B options and baud rate
  'ATPB C0 01': _notAllowed,
  'ATIB10': _notAllowed,
  'ATIB96': _notAllowed,
  'ATIIA13': _notAllowed,
  'ATSI': _notAllowed,
  'ATFI': _notAllowed,
  'ATBI': _notAllowed,
  'ATKW0': _notAllowed,
  // Monitoring and everything else the app has no use for.
  'ATMA': _notAllowed,
  'ATMR07': _notAllowed,
  'ATMT07': _notAllowed,
  'ATMPFECA': _notAllowed,
  'ATDM1': _notAllowed,
  'ATBD': _notAllowed,
  'ATR0': _notAllowed, // responses off: replies stop coming
  'ATR1': _notAllowed,
  'ATCF7E8': _notAllowed,
  'ATCM7FF': _notAllowed,
  'ATCP18': _notAllowed,
  'ATCFC0': _notAllowed,
  'ATCSM0': _notAllowed,
  'ATCS1': _notAllowed,
  'ATJE': _notAllowed,
  'ATJS': _notAllowed,
  'ATTAF1': _notAllowed,
  'ATSRF1': _notAllowed,
  'ATRA': _notAllowed,
  'ATAR': _notAllowed,
  'ATAL': _notAllowed,
  'ATNL': _notAllowed,
  'ATFE': _notAllowed,
  'ATI1': _notAllowed,
  'ATRVV': _notAllowed,
  'ATDPN1': _notAllowed,
  'ATIGN1': _notAllowed,
  // Almost the allowed shape.
  'ATE2': _notAllowed,
  'ATH2': _notAllowed,
  'ATL': _notAllowed,
  'ATS': _notAllowed,
  'ATAT3': _notAllowed,
  'ATAT': _notAllowed,
  'ATST': _notAllowed,
  'ATSTF': _notAllowed,
  'ATSTFFF': _notAllowed,
  'ATSTGG': _notAllowed,
  'ATCEA7': _notAllowed,
  'ATCEA007': _notAllowed,
  'ATCEAZZ': _notAllowed,
  'ATCRA60': _notAllowed,
  'ATCRA6077': _notAllowed,
  'ATCRA18DAF1071': _notAllowed,
  'ATCRAXXX': _notAllowed,
  'ATFCSM2': _notAllowed,
  'ATFCSM': _notAllowed,
  // Headers that are not diagnostic request ids.
  'ATSH0C0': _notADiagnosticId,
  'ATSH000': _notADiagnosticId,
  'ATSH130': _notADiagnosticId,
  'ATSH5FF': _notADiagnosticId,
  'ATSH800': _notADiagnosticId,
  'ATSH7E': _notADiagnosticId,
  'ATSH7E44': _notADiagnosticId,
  'ATSH': _notADiagnosticId,
  'ATSH18DA07F2': _notADiagnosticId,
  'ATSH18DAF107': _notADiagnosticId,
  'ATSH18EF00F9': _notADiagnosticId, // J1939 proprietary
  'ATSH0C0000F9': _notADiagnosticId, // J1939 torque/speed control
  'ATSH0CF00400': _notADiagnosticId,
  'ATSH18DC07F1': _notADiagnosticId,
  'ATSH686AF1': _notADiagnosticId, // a J1850 3-byte header
  'ATSH7E4;ATPP': _notADiagnosticId,
  'ATSH 7E4,04': _notADiagnosticId,
  'ATFCSH0C0': _notADiagnosticId,
  'ATFCSH': _notADiagnosticId,
  'ATFCSH18EF00F9': _notADiagnosticId,
  // "Flow control" that is a frame of the user's choosing.
  'ATFCSD021101': _flowControl, // an ECU reset
  'ATFCSD0414FFFFFF': _flowControl,
  'ATFCSD0104': _flowControl,
  'ATFCSD043101FF00': _flowControl,
  'ATFCSD0330AB07': _flowControl,
  'ATFCSD3100': _flowControl,
  'ATFCSD30000A': _flowControl,
  'ATFCSD30': _flowControl,
  'ATFCSD3000': _flowControl,
  'ATFCSD': _flowControl,
  // The addressed form, without that address set by ATCEA.
  'ATFCSD07300000': _flowControl,
  'ATFCSD12300000': _flowControl,
  'ATFCSD30300000': _flowControl,
};

/// Refused after `ATCEA07`, on top of [_refused].
const _refusedExtended07 = <String, String>{
  '1908FF01': _lengthExtended, // 4 bytes: the length byte reads as service 04
  '010C0D05': _lengthExtended,
  '01 0C 0D 05': _lengthExtended,
  '22F190F18CF187': _lengthExtended, // 7 bytes do not fit one frame
  'ATFCSD03300000': _flowControl, // not the address that was set
  'ATFCSD12300000': _flowControl,
  'ATFCSD0730000A': _flowControl,
  'ATFCSD07310000': _flowControl,
};

const _banner = '\r\rELM327 v2.2\r\r>';

/// What a [_strict] guard refused during the current test. Checked after
/// every test: a refusal deep inside a poll is otherwise just a failed read.
final _strictRefusals = <String>[];

/// A guard that must not refuse anything: the test fails if it does.
ReadOnlyGuard _strict(DataSource inner) => ReadOnlyGuard(inner,
    onRefused: (r) => _strictRefusals.add('${r.command} (${r.message})'));

/// A scripted adapter that remembers everything. Like a real one it answers
/// a reset with its banner and other AT commands with OK; requests get NO
/// DATA. [replies] (keyed by the command without spaces, upper case) says
/// otherwise; with [confirms] false no AT command gets a usable answer.
class _Adapter extends ReplaySource {
  final Map<String, String> replies;
  final bool confirms;
  _Adapter({this.replies = const {}, this.confirms = true}) : super(const {});

  @override
  Future<String> send(String command, {Duration? timeout}) async {
    await super.send(command, timeout: timeout);
    final c = command.replaceAll(' ', '').toUpperCase();
    final scripted = replies[c];
    if (scripted != null) return scripted;
    if (!c.startsWith('AT')) return 'NO DATA\r>';
    if (!confirms) return '\r>';
    return c == 'ATZ' ? _banner : 'OK\r>';
  }
}

class _Repo implements SignalSetRepository {
  final SignalSet set;
  final void Function()? onLoad;
  _Repo(this.set, {this.onLoad});
  @override
  Future<SignalSet> load(VehicleEntry entry) async {
    onLoad?.call();
    return set;
  }
}

SignalSet _load(String path) => SignalSet.parse(File(path).readAsStringSync());

List<File> _bundledSets() => Directory('signalsets')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) =>
        f.path.endsWith('.json') && !f.path.endsWith('signalset.schema.json'))
    .toList()
  ..sort((a, b) => a.path.compareTo(b.path));

Matcher _refusedWith(String message) => throwsA(isA<ReadOnlyViolation>()
    .having((e) => e.message, 'message', message)
    .having((e) => '$e', 'toString', message));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(_strictRefusals.clear);
  tearDown(() => expect(_strictRefusals, isEmpty,
      reason: 'a guard that should let everything through refused these'));

  group('what the guard lets through', () {
    for (final command in _allowed) {
      test('sent: ${ReadOnlyGuard.printable(command)}', () async {
        expect(ReadOnlyGuard.refusal(command), isNull);
        final inner = _Adapter();
        final guard = _strict(inner);
        // The banner tells the guard the adapter is in normal addressing.
        await guard.send('ATZ');
        expect(await guard.send(command), isNotEmpty);
        // Passed on exactly as given.
        expect(inner.sentLog, ['ATZ', command]);
      });
    }

    for (final command in _allowedExtended07) {
      test('sent after ATCEA07: ${ReadOnlyGuard.printable(command)}', () async {
        expect(ReadOnlyGuard.refusal(command, extendedAddress: '07'), isNull);
        final inner = _Adapter();
        final guard = _strict(inner);
        await guard.send('ATZ');
        await guard.send('ATCEA07');
        await guard.send(command);
        expect(inner.sentLog, ['ATZ', 'ATCEA07', command]);
      });
    }

    _refused.forEach((command, message) {
      test('refused: "${ReadOnlyGuard.printable(command)}"', () async {
        expect(ReadOnlyGuard.refusal(command), message);
        final inner = _Adapter();
        final noted = <ReadOnlyViolation>[];
        final guard = ReadOnlyGuard(inner, onRefused: noted.add);
        await guard.send('ATZ');
        await expectLater(guard.send(command), _refusedWith(message));
        // Nothing reached the adapter, and the refusal was reported once.
        expect(inner.sentLog, ['ATZ']);
        expect(noted.single.message, message);
        expect(noted.single.command, isNot(contains(RegExp(r'[\r\n]'))));

        // No more welcome in extended addressing, or before the adapter's
        // state is known.
        if (!command.toUpperCase().replaceAll(' ', '').startsWith('ATFCSD')) {
          expect(
              ReadOnlyGuard.refusal(command, extendedAddress: '07'), message);
          expect(
              ReadOnlyGuard.refusal(command, normalAddressing: false), message);
        }
        final fresh = ReadOnlyGuard(inner);
        await expectLater(
            fresh.send(command), throwsA(isA<ReadOnlyViolation>()));
        expect(inner.sentLog, ['ATZ']);
      });
    });

    _refusedExtended07.forEach((command, message) {
      test('refused after ATCEA07: "$command"', () async {
        expect(ReadOnlyGuard.refusal(command, extendedAddress: '07'), message);
        final inner = _Adapter();
        final guard = ReadOnlyGuard(inner);
        await guard.send('ATZ');
        await guard.send('ATCEA07');
        await expectLater(guard.send(command), _refusedWith(message));
        expect(inner.sentLog, ['ATZ', 'ATCEA07']);
      });
    });

    test('the tables do not overlap', () {
      expect(_allowed.toSet().intersection(_refused.keys.toSet()), isEmpty);
      expect(
          _allowedExtended07
              .toSet()
              .intersection(_refusedExtended07.keys.toSet()),
          isEmpty);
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

    test('an adapter command is allowed as a whole line only', () {
      // Every one- and two-character command there could be: only the ones
      // on the list get through.
      const characters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@';
      const twoCharacterCommands = {
        'ATE0', 'ATE1', 'ATL0', 'ATL1', 'ATS0', 'ATS1', 'ATH0', 'ATH1', //
        'ATRV', 'ATDP', 'ATCS', 'AT@1', 'AT@2',
      };
      for (final a in characters.split('')) {
        expect(ReadOnlyGuard.refusal('AT$a'),
            const {'Z', 'I'}.contains(a) ? isNull : isNotNull,
            reason: 'AT$a');
        for (final b in characters.split('')) {
          final command = 'AT$a$b';
          expect(ReadOnlyGuard.refusal(command),
              twoCharacterCommands.contains(command) ? isNull : isNotNull,
              reason: command);
        }
      }
      // Something allowed with more behind it, or in front, is not allowed.
      for (final allowed in _allowed.where((c) => c.startsWith('AT'))) {
        for (final other in ['PP2CSV01', 'WS', 'MA', 'Z', 'G']) {
          expect(ReadOnlyGuard.refusal('$allowed$other'), isNotNull,
              reason: '$allowed$other');
        }
        expect(ReadOnlyGuard.refusal('ATWS$allowed'), isNotNull);
      }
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

  group('extended addressing: what the guard knows and what follows', () {
    // 6F1: <address> <length> <request>. A control unit with normal
    // addressing reads <address> as the length and <length> as the service,
    // and 04 is "clear fault codes".
    const fourBytes = '1908FF01';
    const sevenBytes = '22F190F18CF187';

    /// Sends [commands], then says whether the adapter is known to be in
    /// normal addressing: only then do 4- and 7-byte requests go out.
    Future<bool> normalAfter(List<String> commands,
        {Map<String, String> replies = const {}}) async {
      final inner = _Adapter(replies: replies);
      final guard = ReadOnlyGuard(inner);
      for (final c in commands) {
        await guard.send(c);
      }
      var sent = 0;
      for (final request in [fourBytes, sevenBytes]) {
        try {
          await guard.send(request);
          sent++;
        } on ReadOnlyViolation catch (e) {
          expect(e.message, _lengthExtended);
        }
      }
      expect(sent, anyOf(0, 2));
      // The other lengths go out either way.
      for (final request in ['22', '0100', '22DDBC', '22F190F18C']) {
        await guard.send(request);
      }
      await guard.send('1906123456FF');
      expect(inner.sentLog.last, '1906123456FF');
      return sent == 2;
    }

    test('unknown at the start of a connection', () async {
      expect(await normalAfter([]), isFalse);
      expect(await normalAfter(['ATE0', 'ATH1', 'ATSP6']), isFalse);
      // No address is known either, so no addressed flow-control data.
      final guard = ReadOnlyGuard(_Adapter());
      await expectLater(
          guard.send('ATFCSD07300000'), _refusedWith(_flowControl));
      await guard.send('ATFCSD300000');
    });

    test('normal once a reset is answered with the adapter\'s banner',
        () async {
      expect(await normalAfter(['ATZ']), isTrue);
      for (final banner in [
        'ELM327 v1.5\r\r>',
        'ATZ\r\r\rELM327 v2.2\r\r>', // echo still on
        '\r\rElm327 v1.4b\r\r>',
        '\r\rOBDII to RS232 Interpreter\rELM327 v1.5\r\r>',
      ]) {
        expect(await normalAfter(['ATZ'], replies: {'ATZ': banner}), isTrue,
            reason: banner);
      }
    });

    test('a reset answered with anything else changes nothing', () async {
      for (final reply in ['OK\r>', '?\r>', '\r>', '', 'STOPPED\r>', '>']) {
        expect(await normalAfter(['ATZ'], replies: {'ATZ': reply}), isFalse,
            reason: reply);
        expect(
            await normalAfter(['ATZ', 'ATCEA01', 'ATZ'],
                replies: {'ATZ': reply}),
            isFalse,
            reason: reply);
      }
    });

    test('on after ATCEA xx, normal again once ATCEA is answered OK', () async {
      expect(await normalAfter(['ATZ', 'ATCEA07']), isFalse);
      expect(
          await normalAfter([
            'ATZ',
            ...extendedAddressingCommands(hdr: '6F1', target: 0x07),
          ]),
          isFalse);
      expect(await normalAfter(['ATZ', 'ATCEA07', 'ATCEA']), isTrue);
      expect(await normalAfter(['ATZ', 'ATCEA07', 'at cea']), isTrue);
      expect(await normalAfter(['ATZ', 'ATCEA07', 'ATZ']), isTrue);
      expect(
          await normalAfter([
            'ATZ',
            ...extendedAddressingCommands(hdr: '6F1', target: 0x07),
            ...normalAddressingCommands,
          ]),
          isTrue);
      // Also from unknown.
      expect(await normalAfter(['ATCEA']), isTrue);
      for (final ok in ['OK\r\r>', 'ATCEA\rOK\r\r>', 'ok\r>', ' OK \r>']) {
        expect(await normalAfter(['ATCEA01', 'ATCEA'], replies: {'ATCEA': ok}),
            isTrue,
            reason: ok);
      }
    });

    test('ATCEA answered with anything but OK changes nothing', () async {
      // The reviewer's sequence: ATCEA01, then ATCEA answered "?", then a
      // 4-byte request (01 04 .. on the bus would be "clear fault codes").
      for (final reply in [
        '?\r>',
        '\r>',
        '',
        'STOPPED\r>',
        'NO DATA\r>',
        'OKAY\r>',
        'NOT OK\r>',
        'ELM327 v2.2\r>',
      ]) {
        expect(
            await normalAfter(['ATZ', 'ATCEA01', 'ATCEA'],
                replies: {'ATCEA': reply}),
            isFalse,
            reason: reply);
        expect(await normalAfter(['ATCEA'], replies: {'ATCEA': reply}), isFalse,
            reason: reply);
      }
    });

    test('ATD is refused, so it clears nothing', () async {
      final inner = _Adapter();
      final guard = ReadOnlyGuard(inner);
      await guard.send('ATZ');
      await guard.send('ATCEA01');
      await expectLater(guard.send('ATD'), _refusedWith(_notAllowed));
      await expectLater(guard.send(fourBytes), _refusedWith(_lengthExtended));
      expect(inner.sentLog, ['ATZ', 'ATCEA01']);
    });

    test('stays on when the reply to the clearing command is lost', () async {
      final guard = ReadOnlyGuard(_FailsOn('ATCEA'));
      await guard.send('ATCEA07');
      await expectLater(guard.send('ATCEA'), throwsStateError);
      await expectLater(guard.send(fourBytes), _refusedWith(_lengthExtended));
      await guard.send('ATFCSD07300000');
    });

    test('on as soon as ATCEA xx is tried, even if its reply is lost',
        () async {
      final inner = _FailsOn('ATCEA07');
      final guard = ReadOnlyGuard(inner);
      await expectLater(guard.send('ATCEA07'), throwsStateError);
      await expectLater(guard.send(fourBytes), _refusedWith(_lengthExtended));
    });

    test('addressed flow-control data: the address ATCEA set, no other',
        () async {
      final inner = _Adapter();
      final guard = ReadOnlyGuard(inner);
      await guard.send('ATZ');
      await expectLater(
          guard.send('ATFCSD07300000'), _refusedWith(_flowControl));
      await guard.send('ATCEA07');
      await guard.send('ATFCSD07300000');
      // The reviewer's case: address 07 set, data for 03.
      await expectLater(
          guard.send('ATFCSD03300000'), _refusedWith(_flowControl));
      await guard.send('ATCEA12');
      await guard.send('ATFCSD12300000');
      await expectLater(
          guard.send('ATFCSD07300000'), _refusedWith(_flowControl));
      await guard.send('ATCEA');
      await expectLater(
          guard.send('ATFCSD12300000'), _refusedWith(_flowControl));
      await guard.send('ATFCSD300000');
      expect(inner.sentLog, [
        'ATZ',
        'ATCEA07',
        'ATFCSD07300000',
        'ATCEA12',
        'ATFCSD12300000',
        'ATCEA',
        'ATFCSD300000',
      ]);
    });
  });

  group('nothing the app itself sends is refused', () {
    test('adapter set-up for both protocols and every extended address',
        () async {
      for (final confirms in [true, false]) {
        final inner = _Adapter(confirms: confirms);
        final guard = _strict(inner);
        for (final protocol in [6, 7]) {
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
          setHeaderCommand('18DB33F1'),
          setReceiveFilterCommand('607'),
          setReceiveFilterCommand('18DAF107'),
          ...SignalCheck.adapterQueries,
        ]) {
          await guard.send(c);
        }
        expect(inner.sentLog, isNotEmpty);
      }
    });

    test('the flow-control data the app sets is <address> 30 00 00', () {
      // CLAUDE.md: the BMW custom flow control is "07 30 00 00".
      expect(extendedAddressingCommands(hdr: '6F1', target: 0x07),
          containsAllInOrder(['ATCEA07', 'ATFCSH6F1', 'ATFCSD07300000']));
    });

    test('no protocol but 6 and 7 is ever set', () {
      for (final protocol in [0, 1, 2, 3, 4, 5, 8, 9]) {
        expect(
            ReadOnlyGuard.refusal(initCommands(obdProtocol: protocol)
                .firstWhere((c) => c.startsWith('ATSP'))),
            _notAllowed,
            reason: '$protocol');
      }
    });

    for (final file in _bundledSets()) {
      test('${file.path}: full poll, drive timing, signal check, sweep',
          () async {
        final set = _load(file.path);
        // A real adapter's answers, and one that never confirms anything
        // (the guard then never learns the addressing mode).
        for (final confirms in [true, false]) {
          final inner = _Adapter(confirms: confirms);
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
          // A DID sweep of each control unit in the set, as the scanner
          // screen's presets start it.
          final units = {
            for (final c in set.commands)
              if (c.hdr != null) (c.hdr!, c.rax, c.eax)
          };
          for (final (hdr, rax, eax) in units) {
            expect(
                UdsScanner.addressingError(
                    hdr: hdr, rax: rax ?? '', eax: eax ?? ''),
                isNull);
            await UdsScanner(
              source: guard,
              requestHeader: hdr,
              responseFilter: rax,
              extendedAddress: eax == null ? null : int.parse(eax, radix: 16),
              is29Bit: set.protocol.canFormat == CanFormat.bits29,
            ).sweep(startDid: 0xF190, endDid: 0xF191);
          }

          // Every request of the set went out, and only reads did.
          final requests =
              inner.sentLog.where((c) => !c.startsWith('AT')).toSet();
          expect(requests, {
            for (final c in set.commands)
              '${c.service}${c.payload}'.toUpperCase(),
            if (units.isNotEmpty) ...['22F190', '22F191'],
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
        }
      });
    }

    test('a DID sweep, normal and extended addressing', () async {
      for (final eax in [null, 0x07]) {
        final inner = _Adapter();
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
      final truck = _Adapter();
      await controller.connectWithSource(truck, hybrid);
      await settle();
      // Guard, then recorder, then the adapter.
      final guard = controller.activeSource as ReadOnlyGuard;
      expect((guard.inner as RecordingSource).inner, same(truck));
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

    test('one guard per connection, from the first moment', () async {
      // An adapter that does not confirm ATCEA: the guard must then keep
      // treating extended addressing as on, whoever asks next.
      final truck = _Adapter(replies: {'ATCEA': '?\r>'});
      DataSource? whileConnecting;
      late final AppController c;
      c = AppController(
          repository:
              _Repo(set, onLoad: () => whileConnecting = c.activeSource),
          captureStore: CaptureStore.inDirectory(dir))
        ..pollInterval = const Duration(hours: 1);
      addTearDown(c.dispose);
      await c.connectWithSource(truck, hybrid);
      await settle();

      // The source the tools could reach before the signal set was loaded
      // is the very guard the session goes on with.
      expect(whileConnecting, isA<ReadOnlyGuard>());
      expect(c.activeSource, same(whileConnecting));

      // The reset at connect was answered with the banner: normal addressing.
      await c.withAdapter((s) => s.send('1908FF01'));
      await c.withAdapter((s) => s.send('ATCEA01'));
      await c.withAdapter((s) => s.send('ATCEA')); // answered "?"
      await expectLater(
          c.activeSource!.send('1908FF01'), _refusedWith(_lengthExtended));
      await expectLater(c.withAdapter((s) => s.send('1908FF01')),
          _refusedWith(_lengthExtended));
      expect(truck.sentLog.where((x) => x == '1908FF01'), hasLength(1));
      await c.disconnect();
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
      expect(demo.recordingName, isNull);
      await expectLater(
          demo.activeSource!.send('1101'), throwsA(isA<ReadOnlyViolation>()));
      await expectLater(demo.withAdapter((s) => s.send('ATPP2CSV01')),
          throwsA(isA<ReadOnlyViolation>()));
      await demo.disconnect();
      demo.dispose();
    });

    testWidgets('terminal: a refused command says so in one line',
        (tester) async {
      final truck = _Adapter();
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
      expect(find.text(_notAllowed), findsOneWidget);
      expect(truck.sentLog, hasLength(sentBefore));

      // What is allowed still goes out and shows the adapter's answer.
      await type('ATRV');
      expect(truck.sentLog.sublist(sentBefore), ['ATRV']);
      expect(find.text('OK\r>'.trim()), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.disconnect);
    });

    for (final (vehicleId, path, protocol) in [
      (
        'Ford-F-150-Hybrid-2021',
        'signalsets/Ford-F-150-Hybrid-2021/v01.json',
        6
      ),
      ('Cadillac-Lyriq-2025', 'signalsets/Cadillac-Lyriq-2025/v03.json', 7),
    ]) {
      testWidgets(
          'terminal handshake on $vehicleId: the vehicle\'s protocol, '
          'nothing refused', (tester) async {
        final c = AppController(repository: _Repo(_load(path)))
          ..pollInterval = const Duration(hours: 1);
        addTearDown(c.dispose);
        final adapter = _Adapter();
        await tester.runAsync(() async {
          await c.connectWithSource(
              adapter,
              SignalSetRepository.catalogue
                  .firstWhere((v) => v.id == vehicleId));
          await settle();
        });
        await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
          value: c,
          child: const MaterialApp(home: TerminalScreen()),
        ));
        final sentBefore = adapter.sentLog.length;

        await tester.tap(find.text('Run handshake'));
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // All thirteen went out: none was refused.
        expect(adapter.sentLog.sublist(sentBefore), [
          'ATZ', 'ATE0', 'ATL0', 'ATS0', 'ATH1', 'ATSP$protocol', //
          'ATI', 'ATRV', 'ATDPN', '0100', '010C', '010D', '0142',
        ]);

        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(c.disconnect);
      });
    }

    testWidgets(
        'DID scanner: bad addressing is refused before anything is sent and '
        'does not leave polling paused', (tester) async {
      // No capture store: a finished sweep is then not written to a file,
      // which would need real I/O in the middle of the widget test.
      final controller = AppController(repository: _Repo(set))
        ..pollInterval = const Duration(hours: 1);
      addTearDown(controller.dispose);
      final truck = _Adapter();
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
      const badHeader = 'Tester hdr must be a diagnostic id: 6xx, 7xx, '
          '18DAxxF1 or 18DBxxF1.';
      await sweep(eax: '07', hdr: '7E4\rATPP2CSV01');
      expect(find.text(badHeader), findsOneWidget);
      await sweep(hdr: '0C0');
      expect(find.text(badHeader), findsOneWidget);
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
      expect(check('7DF', '', ''), isNull);
      expect(check('600', '', ''), isNull);
      expect(check('18db33f1', '', ''), isNull);
    });

    test('a header the scanner accepts is one the guard lets ATSH set', () {
      for (final hdr in [
        '6F1', '6f1', '7E4', '7DF', '600', '7FF', '18DA07F1', '18DB33F1', //
        '0C0', '000', '130', '5FF', '800', '18DA07F2', '18DAF107', '18EF00F9',
        '0CF00400', '18DC07F1', '7E', '7E44',
      ]) {
        final accepted = check(hdr, '', '') == null;
        expect(ReadOnlyGuard.refusal(setHeaderCommand(hdr)) == null, accepted,
            reason: hdr);
        expect(isDiagnosticIdHex(hdr), accepted, reason: hdr);
      }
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
        '7E4ATWS',
        // Well-formed CAN ids that are not diagnostic request ids.
        '0C0',
        '000',
        '130',
        '5FF',
        '800',
        '18DA07F2',
        '18DAF107',
        '18EF00F9',
        '0CF00400',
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
