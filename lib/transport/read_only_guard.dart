/// The app's read-only rule, enforced at the one place every command to the
/// adapter passes through.
///
/// [ReadOnlyGuard] wraps the live [DataSource]. It forwards read requests
/// (services 22, 19, 01) and harmless adapter (AT) commands, and refuses
/// everything else before it reaches the adapter: other services, text that
/// is not one clean command, adapter commands that write its stored settings,
/// and adapter commands that would let a "read" go out as a different frame.
/// Pure Dart.
library;

import '../protocol/uds.dart';
import 'data_source.dart';

/// A command the app refused to send. Nothing reached the adapter.
class ReadOnlyViolation implements Exception {
  /// The command as given, with control characters made visible.
  final String command;

  /// One line for the user, starting "Not sent:".
  final String message;

  const ReadOnlyViolation(this.command, this.message);

  @override
  String toString() => message;
}

/// A [DataSource] that only lets reads through to [inner].
///
/// Allowed:
///  * a hex request of 1 to 7 bytes whose first byte is 22, 19 or 01
///    ([readServices]); spaces and letter case do not matter;
///  * an AT command made of letters and digits (plus `AT@1`, `AT@2`), unless
///    it starts with one of [blockedAdapterCommands].
///
/// Refused (throws [ReadOnlyViolation], [inner] is not called):
///  * anything with a character outside printable ASCII. A CR or LF would
///    hand the adapter a second command behind the checked one;
///  * anything that is neither of the two forms above, e.g. OBDLink `ST...`
///    commands;
///  * `ATFCSD` with data that is not a flow-control frame, see
///    [_flowControlData];
///  * a 4-byte request while the adapter inserts an extended-address byte,
///    see [_extendedAddressing].
class ReadOnlyGuard implements DataSource {
  final DataSource inner;

  /// Told about each refused command (the session recording notes it). An
  /// error thrown here is ignored.
  final void Function(ReadOnlyViolation refused)? onRefused;

  ReadOnlyGuard(this.inner, {this.onRefused});

  /// AT commands that are refused, as the text right after "AT". Matched as
  /// a prefix at that position only: `ATSD` is blocked, `ATFCSD` is not.
  ///
  /// The first five write the adapter's stored settings or change the link
  /// to it. The rest:
  ///  * `CV` stores a voltage calibration, `LP` puts the adapter to sleep;
  ///  * `WM` sets bytes the adapter then sends by itself on K-line protocols;
  ///  * `CAF0` turns CAN auto-formatting off, after which the first typed
  ///    byte is the frame's length byte and not the service: `0104` would go
  ///    out as service 04 (clear fault codes).
  static const blockedAdapterCommands = <String>[
    'PP', // programmable parameters (EEPROM)
    'WS', // warm start
    'BRD', // baud rate divisor
    'BRT', // baud rate timeout
    'SD', // save data byte (EEPROM)
    'CV',
    'LP',
    'WM',
    'CAF0',
  ];

  static const readsOnlyMessage =
      'Not sent: this app only sends read requests (22, 19, 01)';
  static const _notOneCommand =
      'Not sent: one command per line, letters, digits and spaces only';
  static const _notACommand =
      'Not sent: not a hex request or an adapter (AT) command';
  static const _tooLong = 'Not sent: a request is at most 7 bytes';
  static const _blocked = 'Not sent: this adapter command is blocked (it '
      'changes stored adapter settings or how requests are framed)';
  static const _badFlowControl = 'Not sent: flow-control data must be '
      '30 xx xx, or an address byte followed by 30 00 00';
  static const _fourBytesExtended = 'Not sent: a 4-byte request is not sent '
      'while extended addressing is on or unknown (ATCEA turns it off)';

  static final _notPlain = RegExp(r'[^\x20-\x7E]');
  static final _hexBytes = RegExp(r'^(?:[0-9A-F]{2})+$');
  static final _adapterCommand = RegExp(r'^(?:@[12]|[0-9A-Z]+)$');

  /// What `ATFCSD` may set: a flow-control frame, `30 <block size> <st min>`,
  /// or under extended addressing `<address> 30 00 00`. The adapter sends
  /// these bytes by itself when a long reply starts, so anything else here
  /// would be a frame of the user's choosing (`02 11 01` is an ECU reset).
  static final _flowControlData =
      RegExp(r'^(?:30(?:[0-9A-F]{2}){0,2}|[0-9A-F]{2}30(?:00){0,2})$');

  /// Whether the adapter is (or may be) putting an extended-address byte in
  /// front of each request (`ATCEA xx`). The frame is then
  /// `<address> <length> <request>`, and a control unit with normal
  /// addressing on the same CAN id reads `<address>` as the length and
  /// `<length>` as the service. Length 04 is "clear fault codes", so 4-byte
  /// requests are refused in this mode. (1, 2, 3, 5, 6 and 7 are reads.)
  ///
  /// Unknown, so assumed on, until a reset or `ATCEA` has gone through.
  bool _extendedAddressing = true;

  /// Why [command] would be refused, or null when it may be sent.
  static String? refusal(String command, {bool extendedAddressing = false}) {
    if (_notPlain.hasMatch(command)) return _notOneCommand;
    final c = _compact(command);
    if (c.startsWith('AT')) return _adapterRefusal(c.substring(2));
    if (!_hexBytes.hasMatch(c)) return _notACommand;
    if (!readServices.contains(int.parse(c.substring(0, 2), radix: 16))) {
      return readsOnlyMessage;
    }
    if (c.length > 14) return _tooLong;
    if (extendedAddressing && c.length == 8) return _fourBytesExtended;
    return null;
  }

  static String? _adapterRefusal(String rest) {
    if (!_adapterCommand.hasMatch(rest)) return _notACommand;
    if (blockedAdapterCommands.any(rest.startsWith)) return _blocked;
    if (rest.startsWith('FCSD') &&
        !_flowControlData.hasMatch(rest.substring(4))) {
      return _badFlowControl;
    }
    return null;
  }

  /// [command] the way the adapter reads it: no spaces, upper case.
  static String _compact(String command) =>
      command.replaceAll(' ', '').toUpperCase();

  /// [command] on one line, control and non-ASCII characters written as
  /// `\r`, `\n` or `\u{..}`, and cut to a sensible length.
  static String printable(String command) {
    final out = StringBuffer();
    for (final rune in command.runes.take(80)) {
      if (rune == 0x0D) {
        out.write(r'\r');
      } else if (rune == 0x0A) {
        out.write(r'\n');
      } else if (rune < 0x20 || rune > 0x7E) {
        out.write('\\u{${rune.toRadixString(16)}}');
      } else {
        out.writeCharCode(rune);
      }
    }
    if (command.runes.length > 80) out.write('...');
    return out.toString();
  }

  @override
  String get name => inner.name;
  @override
  bool get isConnected => inner.isConnected;
  @override
  Future<void> connect() => inner.connect();
  @override
  Future<void> disconnect() => inner.disconnect();

  @override
  Future<String> send(String command, {Duration? timeout}) async {
    final reason = refusal(command, extendedAddressing: _extendedAddressing);
    if (reason != null) {
      final refused = ReadOnlyViolation(printable(command), reason);
      try {
        onRefused?.call(refused);
      } on Object {
        // Noting it is best-effort; the refusal itself must still be thrown.
      }
      throw refused;
    }
    final c = _compact(command);
    // On before the command goes out (it may take effect even if the reply
    // is lost); off only once a reset or a clear has been answered.
    if (c.startsWith('ATCEA') && c.length > 5) _extendedAddressing = true;
    final reply = await inner.send(command, timeout: timeout);
    if (c == 'ATCEA' || c == 'ATZ' || c == 'ATD') _extendedAddressing = false;
    return reply;
  }
}
