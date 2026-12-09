import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/app_controller.dart';
import '../transport/read_only_guard.dart';
import 'share_sheet.dart';

/// Raw ELM327 terminal: send AT commands and read requests and see exactly
/// what the adapter returns. This is the first thing to reach for when the
/// dashboard is silent — it distinguishes "adapter not responding" from
/// "adapter fine, car not answering" from "wrong protocol".
///
/// Read-only like the rest of the app: everything typed goes through
/// [AppController.activeSource], which refuses anything that is not a read
/// or one of the adapter commands the app itself uses (see [ReadOnlyGuard]);
/// a refused command is shown as "Not sent: ...".
class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key});

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _Entry {
  final String cmd;
  final String response;
  final bool failed;
  _Entry(this.cmd, this.response, {this.failed = false});
}

class _TerminalScreenState extends State<TerminalScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<_Entry> _log = [];
  bool _busy = false;

  /// The dashboard's own reads stay paused while the terminal is open: the
  /// adapter takes one command at a time, and a poll between two typed
  /// commands would change the header the first one set.
  late final AppController _controller = context.read<AppController>();
  late final Future<void> _adapterHeld = _controller.holdAdapter();

  @override
  void initState() {
    super.initState();
    _adapterHeld.ignore();
  }

  /// Ordered probe that answers "can we talk to this car at all?".
  /// ATZ/ATE0/ATI prove the adapter responds; ATDPN reports the protocol in
  /// use; 0100 is the standard "which PIDs do you support" request — if
  /// that answers, the vehicle bus is genuinely reachable.
  ///
  /// [obdProtocol] is the connected vehicle's (`ATSP6` or `ATSP7`), the one
  /// the app's own set-up uses: the read-only guard lets no other through,
  /// and the dashboard's reads resume on it when this screen closes.
  static List<String> _handshake(int obdProtocol) => [
        'ATZ', 'ATE0', 'ATL0', 'ATS0', 'ATH1', 'ATSP$obdProtocol',
        'ATI', 'ATRV', 'ATDPN', '0100', '010C', '010D', '0142',
      ];

  Future<void> _send(String cmd) async {
    final c = context.read<AppController>();
    final source = c.activeSource;
    if (source == null) {
      setState(() => _log.add(_Entry(cmd, 'not connected', failed: true)));
      return;
    }
    setState(() => _busy = true);
    try {
      await _adapterHeld;
      final resp = await source.send(cmd, timeout: const Duration(seconds: 6));
      setState(() => _log.add(_Entry(cmd, resp.trim())));
    } on ReadOnlyViolation catch (e) {
      setState(() => _log.add(_Entry(cmd, e.message, failed: true)));
    } catch (e) {
      setState(() => _log.add(_Entry(cmd, '$e', failed: true)));
    } finally {
      setState(() => _busy = false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    }
  }

  Future<void> _runHandshake() async {
    final protocol = _controller.signalSet?.protocol.obdProtocol ?? 6;
    for (final cmd in _handshake(protocol)) {
      if (!mounted) return;
      await _send(cmd);
    }
  }

  String _transcript() => _log
      .map((e) => '>>> ${e.cmd}\n${e.response}')
      .join('\n\n');

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Adapter terminal'),
        actions: [
          if (c.bleSource case final ble?)
            IconButton(
              tooltip: 'BLE diagnostics',
              icon: const Icon(Icons.bluetooth_searching),
              onPressed: () => setState(() => _log.add(_Entry(
                    'BLE diagnostics',
                    ble.diagnosticsDump(),
                  ))),
            ),
          if (_log.isNotEmpty) ...[
            Builder(
              builder: (button) => IconButton(
                tooltip: 'Share transcript',
                icon: const Icon(Icons.share),
                onPressed: () => shareFrom(button,
                    text: _transcript(), subject: 'OBD terminal transcript'),
              ),
            ),
            IconButton(
              tooltip: 'Clear',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(_log.clear),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    c.activeSource == null
                        ? 'Not connected — connect an adapter first.'
                        : 'Connected: ${c.activeSource!.name}. Dashboard '
                            'readings pause while this screen is open.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                FilledButton.icon(
                  onPressed:
                      _busy || c.activeSource == null ? null : _runHandshake,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Run handshake'),
                ),
              ],
            ),
          ),
          const Divider(height: 16),
          Expanded(
            child: _log.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Tap "Run handshake" to check the adapter and the '
                        'vehicle bus:\n\n'
                        'ATI / ATRV → adapter alive, battery voltage\n'
                        'ATDPN → OBD protocol in use\n'
                        '0100 → vehicle answers (bus reachable)\n\n'
                        'Or type a command below. Only read requests '
                        '(22, 19, 01) and the adapter commands the app '
                        'itself uses are sent.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: _log.length,
                    itemBuilder: (_, i) {
                      final e = _log[i];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('>>> ${e.cmd}',
                                style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12)),
                            SelectableText(
                              e.response.isEmpty ? '(empty)' : e.response,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: e.failed
                                    ? Theme.of(context).colorScheme.error
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      autocorrect: false,
                      enableSuggestions: false,
                      textCapitalization: TextCapitalization.characters,
                      decoration: const InputDecoration(
                        labelText: 'Command (e.g. 0100, ATDPN)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: (v) {
                        if (v.trim().isEmpty) return;
                        _send(v.trim());
                        _input.clear();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _busy || c.activeSource == null
                        ? null
                        : () {
                            final v = _input.text.trim();
                            if (v.isEmpty) return;
                            _send(v);
                            _input.clear();
                          },
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _controller.releaseAdapter();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }
}
