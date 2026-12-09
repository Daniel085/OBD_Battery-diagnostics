/// The app's read-only rule, enforced at the one place every command to the
/// adapter passes through.
///
/// [ReadOnlyGuard] wraps the live [DataSource]. It forwards read requests
/// (services 22, 19, 01) and the short list of adapter (AT) commands the app
/// has a use for, and refuses everything else before it reaches the adapter:
/// other services, text that is not one clean command, and every adapter
/// command that is not on the list. Pure Dart.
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
/// Spaces and letter case do not matter. Allowed:
///  * a hex request whose first byte is 22, 19 or 01 ([readServices]), 1 to
///    7 bytes long; while the adapter is, or may be, in extended addressing
///    only 1, 2, 3, 5 or 6 bytes (see [_normalAddressing]);
///  * an AT command that is, as a whole, one of [allowedAdapterCommands], or
///    `ATFCSD<xx>300000` where `xx` is the extended address last set with
///    `ATCEA<xx>`.
///
/// Everything else is refused: [send] throws [ReadOnlyViolation] and [inner]
/// is not called. That includes anything with a character outside printable
/// ASCII (a CR or LF would hand the adapter a second command behind the
/// checked one) and anything that is neither of the two forms above, such as
/// OBDLink `ST...` commands.
class ReadOnlyGuard implements DataSource {
  final DataSource inner;

  /// Told about each refused command (the session recording notes it). An
  /// error thrown here is ignored.
  final void Function(ReadOnlyViolation refused)? onRefused;

  ReadOnlyGuard(this.inner, {this.onRefused});

  /// A CAN id diagnostic requests are sent from: 11-bit `6xx` / `7xx`, or
  /// 29-bit `18DAxxF1` (to one control unit) / `18DBxxF1` (to all). No other
  /// id can be set as the header, so a "read" cannot be put on an id where
  /// its bytes are a control message.
  static const _diagnosticId = '(?:[67][0-9A-F]{2}|18D[AB][0-9A-F]{2}F1)';

  /// Every adapter command that is sent, as the text after "AT" (regular
  /// expressions; the whole command must match one). Nothing here writes the
  /// adapter's stored settings, changes the link to it, picks a protocol
  /// other than CAN at 500 kbit/s, turns off the framing the service check
  /// relies on, or makes the adapter send bytes of the user's choosing.
  static const allowedAdapterCommands = <String>[
    // Reset and output format.
    'Z',
    'E[01]',
    'L[01]',
    'S[01]',
    'H[01]',
    // Protocol: ISO 15765-4 CAN at 500 kbit/s, 11-bit (6) or 29-bit (7).
    'SP[67]',
    // Timing.
    'AT[012]',
    'ST[0-9A-F]{2}',
    // Header: a diagnostic request id.
    'SH$_diagnosticId',
    // Receive filter (listening only): clear, 11-bit or 29-bit id.
    'CRA(?:[0-9A-F]{3}|[0-9A-F]{8})?',
    // Framing: auto-formatting on (never off), extended address clear / set.
    'CAF1',
    'CEA(?:[0-9A-F]{2})?',
    // Flow control: sent from a diagnostic id; data `30 00 00` (continue to
    // send, no limits); adapter-defined or user-defined mode.
    // `ATFCSD<xx>300000` is checked against the extended address in [send].
    'FCSH$_diagnosticId',
    'FCSD300000',
    'FCSM[01]',
    // Queries: identity, supply voltage, protocol, ignition input, CAN
    // status, programmable-parameter summary.
    'I',
    '@[12]',
    'RV',
    'DPN?',
    'IGN',
    'CS',
    'PPS',
  ];

  static const readsOnlyMessage =
      'Not sent: this app only sends read requests (22, 19, 01)';
  static const _notOneCommand =
      'Not sent: one command per line, letters, digits and spaces only';
  static const _notACommand =
      'Not sent: not a hex request or an adapter (AT) command';
  static const _tooLong = 'Not sent: a request is at most 7 bytes';
  static const _notAllowed = 'Not sent: this adapter command is not one the '
      'app sends (only its own set-up commands and queries are)';
  static const _notADiagnosticId = 'Not sent: the header must be a '
      'diagnostic id (6xx, 7xx, 18DAxxF1 or 18DBxxF1)';
  static const _badFlowControl = 'Not sent: flow-control data must be '
      '30 00 00, or the address set with ATCEA followed by 30 00 00';
  static const _lengthExtended = 'Not sent: only requests of 1, 2, 3, 5 or 6 '
      'bytes are sent while extended addressing is on or unknown (ATCEA '
      'answered OK turns it off)';

  static final _notPlain = RegExp(r'[^\x20-\x7E]');
  static final _hexBytes = RegExp(r'^(?:[0-9A-F]{2})+$');
  static final _adapterCommand =
      RegExp('^AT(?:${allowedAdapterCommands.join('|')})\$');
  static final _addressedFlowControl = RegExp(r'^ATFCSD([0-9A-F]{2})300000$');
  static final _setExtendedAddress = RegExp(r'^ATCEA([0-9A-F]{2})$');

  /// True once the adapter is known to be in normal addressing: `ATCEA` was
  /// answered `OK`, or `ATZ` with the adapter's `ELM327` banner. Any other
  /// reply to them, a lost reply, or `ATCEA<xx>` being sent leaves or makes
  /// it false, which means extended addressing is on or cannot be ruled out.
  ///
  /// Under extended addressing a frame is `<address> <length> <request>`,
  /// and a control unit with normal addressing on the same CAN id reads
  /// `<address>` as the length and `<length>` as the service. Length 04 is
  /// "clear fault codes" (1, 2, 3, 5 and 6 are reads), and 7 bytes no longer
  /// fit one frame. So while this is false only 1, 2, 3, 5 and 6 bytes go.
  bool _normalAddressing = false;

  /// The address of the last `ATCEA<xx>` sent and not known to be cleared.
  /// `ATFCSD<xx>300000` (the flow-control frame `<xx> 30 00 00`) is allowed
  /// for this address only.
  String? _extendedAddress;

  /// Why [command] would be refused, or null when it may be sent.
  ///
  /// [extendedAddress] is the address set with `ATCEA<xx>`, if one is.
  /// [normalAddressing] false means the addressing mode is not known.
  static String? refusal(String command,
      {bool normalAddressing = true, String? extendedAddress}) {
    if (_notPlain.hasMatch(command)) return _notOneCommand;
    final c = _compact(command);
    if (c.startsWith('AT')) return _adapterRefusal(c, extendedAddress);
    if (!_hexBytes.hasMatch(c)) return _notACommand;
    if (!readServices.contains(int.parse(c.substring(0, 2), radix: 16))) {
      return readsOnlyMessage;
    }
    final bytes = c.length ~/ 2;
    if (bytes > 7) return _tooLong;
    if ((!normalAddressing || extendedAddress != null) &&
        (bytes == 4 || bytes == 7)) {
      return _lengthExtended;
    }
    return null;
  }

  static String? _adapterRefusal(String c, String? extendedAddress) {
    if (_adapterCommand.hasMatch(c)) return null;
    if (c.startsWith('ATFCSD')) {
      final address = _addressedFlowControl.firstMatch(c)?.group(1);
      return address != null && address == extendedAddress?.toUpperCase()
          ? null
          : _badFlowControl;
    }
    if (c.startsWith('ATSH') || c.startsWith('ATFCSH')) {
      return _notADiagnosticId;
    }
    return _notAllowed;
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
    final reason = refusal(command,
        normalAddressing: _normalAddressing, extendedAddress: _extendedAddress);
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
    // On before the command goes out: it may take effect even if the reply
    // is lost.
    final address = _setExtendedAddress.firstMatch(c)?.group(1);
    if (address != null) {
      _normalAddressing = false;
      _extendedAddress = address;
    }
    final reply = await inner.send(command, timeout: timeout);
    // Off only on the adapter's word for it; any other reply changes nothing.
    if ((c == 'ATCEA' && _answeredOk(reply)) ||
        (c == 'ATZ' && reply.toUpperCase().contains('ELM327'))) {
      _normalAddressing = true;
      _extendedAddress = null;
    }
    return reply;
  }

  /// One of the reply's lines is exactly `OK` (an echoed command or blank
  /// lines around it do not matter).
  static bool _answeredOk(String reply) => reply
      .split(RegExp(r'[\r\n>]+'))
      .any((line) => line.trim().toUpperCase() == 'OK');
}
