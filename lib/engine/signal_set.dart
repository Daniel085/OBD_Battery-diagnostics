/// In-memory model of a per-vehicle signal set (OBDb v3 JSON schema).
///
/// A signal set is a list of [Command]s. Each command is one request (a UDS
/// service + payload, or a J1979 mode + PID) addressed to an ECU, plus the list
/// of [Signal]s decoded from that command's response payload.
library;

import 'dart:convert';

import '../protocol/uds.dart';
import 'formula.dart';

export 'formula.dart' show SignalFormat;

enum CanFormat { bits11, bits29 }

CanFormat _canFormatFromString(String s) {
  switch (s) {
    case '11bit':
      return CanFormat.bits11;
    case '29bit':
      return CanFormat.bits29;
    default:
      throw FormatException('Unknown canFormat: $s');
  }
}

class Protocol {
  final CanFormat canFormat;
  final int? obdProtocol;
  final String? note;

  const Protocol({required this.canFormat, this.obdProtocol, this.note});

  factory Protocol.fromJson(Map<String, dynamic> j) => Protocol(
        canFormat: _canFormatFromString(j['canFormat'] as String),
        obdProtocol: (j['obdProtocol'] as num?)?.toInt(),
        note: j['note'] as String?,
      );
}

class Signal {
  final String id;
  final String name;
  final String? group;
  final SignalFormat fmt;

  const Signal({
    required this.id,
    required this.name,
    this.group,
    required this.fmt,
  });

  factory Signal.fromJson(Map<String, dynamic> j) => Signal(
        id: j['id'] as String,
        name: j['name'] as String,
        group: j['group'] as String?,
        fmt: SignalFormat.fromJson(j['fmt'] as Map<String, dynamic>),
      );
}

final _canIdHex = RegExp(r'^(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{8})$');
final _hexByte = RegExp(r'^[0-9A-Fa-f]{2}$');
final _hexBytes = RegExp(r'^(?:[0-9A-Fa-f]{2})*$');

/// A CAN id as the adapter takes it (`hdr`, `rax`): 3 hex digits (11-bit) or
/// 8 (29-bit), nothing else. These go into adapter commands as they are, so
/// anything looser could carry a second command.
bool isCanIdHex(String s) => _canIdHex.hasMatch(s);

/// An extended-address byte (`eax`): exactly 2 hex digits.
bool isAddressByteHex(String s) => _hexByte.hasMatch(s);

class Command {
  /// Request CAN id / tester address (hex string, e.g. "6F1"). Sent via AT SH.
  final String? hdr;

  /// Expected response CAN id (hex string, e.g. "607"). Sent via AT CRA.
  final String? rax;

  /// Optional extended/target address byte for BMW tester addressing (e.g. "07").
  final String? eax;

  /// UDS/J1979 service byte (hex, e.g. "22", "01", "19").
  final String service;

  /// Service payload (hex, e.g. a 2-byte DID "DDBC" or 1-byte PID "0C").
  /// May be empty for services that take no argument.
  final String payload;

  final List<Signal> signals;

  /// Minimum seconds between reads of this command in a full poll (OBDb
  /// `freq`). Null = read on every poll. For values that barely move
  /// (lifetime counters, ageing figures) on a bus where each read is slow.
  final double? freq;

  const Command({
    this.hdr,
    this.rax,
    this.eax,
    required this.service,
    required this.payload,
    required this.signals,
    this.freq,
  });

  factory Command.fromJson(Map<String, dynamic> j) {
    final cmd = (j['cmd'] as Map<String, dynamic>);
    if (cmd.length != 1) {
      throw const FormatException('cmd must have exactly one {service: payload} entry');
    }
    final entry = cmd.entries.first;
    final service = entry.key;
    final payload = entry.value as String? ?? '';
    // Read-only: a signal set can ask for reads and nothing else.
    if (!_hexByte.hasMatch(service) ||
        !readServices.contains(int.parse(service, radix: 16))) {
      throw FormatException('cmd service "$service" is not a read service '
          '(22, 19 or 01); this app is read-only');
    }
    if (!_hexBytes.hasMatch(payload) || payload.length > 12) {
      throw FormatException('cmd payload "$payload" must be whole hex bytes, '
          'at most 6 (request "$service$payload")');
    }
    final hdr = j['hdr'] as String?;
    final rax = j['rax'] as String?;
    final eax = j['eax'] as String?;
    for (final (key, value) in [('hdr', hdr), ('rax', rax)]) {
      if (value != null && !isCanIdHex(value)) {
        throw FormatException(
            '$key "$value" must be 3 or 8 hex digits (request '
            '"$service$payload")');
      }
    }
    if (eax != null && !isAddressByteHex(eax)) {
      throw FormatException(
          'eax "$eax" must be 2 hex digits (request "$service$payload")');
    }
    if (eax != null && payload.length == 6) {
      // See ReadOnlyGuard: under extended addressing the length byte of a
      // 4-byte request can be read as service 04 by other control units.
      throw FormatException('a 4-byte request cannot be sent with eax '
          '(request "$service$payload")');
    }
    return Command(
      hdr: hdr,
      rax: rax,
      eax: eax,
      service: service,
      payload: payload,
      signals: (j['signals'] as List<dynamic>? ?? const [])
          .map((s) => Signal.fromJson(s as Map<String, dynamic>))
          .toList(growable: false),
      freq: (j['freq'] as num?)?.toDouble(),
    );
  }

  /// The request bytes to send as the UDS/J1979 message data (service + payload).
  /// e.g. service "22" + payload "DDBC" -> [0x22, 0xDD, 0xBC].
  List<int> requestBytes() => _hexToBytes(service + payload);

  /// The identifier bytes that a valid response will echo back, immediately
  /// after the positive-response service byte (service | 0x40):
  ///  - UDS 0x22: the 2-byte DID.
  ///  - J1979 0x01: the 1-byte PID.
  ///  - others: whatever the payload was (best effort).
  List<int> echoedIdentifierBytes() => _hexToBytes(payload);
}

/// Remembers when each command was last read so a full poll can skip the
/// ones whose [Command.freq] has not elapsed yet. A failed read is not
/// recorded, so it is retried on the next poll.
class PollSchedule {
  final Map<Command, DateTime> _lastRead = {};

  bool isDue(Command command, DateTime now) {
    final freq = command.freq;
    final last = _lastRead[command];
    if (freq == null || last == null) return true;
    return now.difference(last).inMilliseconds >= freq * 1000;
  }

  void markRead(Command command, DateTime now) => _lastRead[command] = now;

  void reset() => _lastRead.clear();
}

class SignalSet {
  final String vehicle;
  final String? description;
  final Protocol protocol;
  final List<Command> commands;

  /// The pack's rated (as-new, nameplate) capacity in Ah (`pack.ratedAh`),
  /// when the signal set gives one. Used to turn lifetime charge throughput
  /// into equivalent full cycles.
  final double? ratedAh;

  /// Rated pack energy in kWh on the scale the vehicle's SOC uses
  /// (`pack.ratedKwh`) and nominal pack voltage (`pack.nominalVoltage`).
  /// The capacity test grades against them; without both it is not offered.
  final double? ratedKwh;
  final double? nominalVoltage;

  const SignalSet({
    required this.vehicle,
    this.description,
    required this.protocol,
    required this.commands,
    this.ratedAh,
    this.ratedKwh,
    this.nominalVoltage,
  });

  factory SignalSet.fromJson(Map<String, dynamic> j) => SignalSet(
        vehicle: j['vehicle'] as String,
        description: j['description'] as String?,
        protocol: Protocol.fromJson(j['protocol'] as Map<String, dynamic>),
        commands: (j['commands'] as List<dynamic>)
            .map((c) => Command.fromJson(c as Map<String, dynamic>))
            .toList(growable: false),
        ratedAh: _packNumber(j, 'ratedAh'),
        ratedKwh: _packNumber(j, 'ratedKwh'),
        nominalVoltage: _packNumber(j, 'nominalVoltage'),
      );

  static double? _packNumber(Map<String, dynamic> j, String key) =>
      ((j['pack'] as Map<String, dynamic>?)?[key] as num?)?.toDouble();

  factory SignalSet.parse(String jsonSource) =>
      SignalSet.fromJson(jsonDecode(jsonSource) as Map<String, dynamic>);

  /// All signals across all commands, keyed by signal id.
  Map<String, Signal> get signalsById {
    final m = <String, Signal>{};
    for (final c in commands) {
      for (final s in c.signals) {
        m[s.id] = s;
      }
    }
    return m;
  }
}

List<int> _hexToBytes(String hex) {
  final clean = hex.replaceAll(RegExp(r'\s'), '');
  if (clean.length.isOdd) {
    throw FormatException('Hex string must have even length: "$hex"');
  }
  final out = <int>[];
  for (int i = 0; i < clean.length; i += 2) {
    out.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  return out;
}
