import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/app_controller.dart';

/// Shown at the top of every connected screen (dashboard, drive, capacity)
/// when the connection has failed or dropped. Before this, only Home showed
/// the error, so the other screens kept the last values on screen as if
/// they were live (team review 2026-12-01).
///
/// Says what happened, how old the values still on screen are, and offers
/// to reconnect to the same adapter without going back to the adapter list.
/// While a reconnect is under way it says so. Draws nothing otherwise.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key});

  static String _clock(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    final l = t.toLocal();
    return '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final cs = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    if (c.phase == ConnectionPhase.connecting ||
        c.phase == ConnectionPhase.initializing) {
      return Semantics(
        liveRegion: true,
        child: Material(
          color: cs.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(children: [
              const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(c.phase == ConnectionPhase.connecting
                    ? 'Connecting to the adapter…'
                    : 'Setting up the adapter…'),
              ),
            ]),
          ),
        ),
      );
    }

    if (c.phase != ConnectionPhase.error) return const SizedBox.shrink();

    final at = c.lastReadAt;
    return Semantics(
      liveRegion: true,
      child: Material(
        color: cs.errorContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.link_off, color: cs.onErrorContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.errorMessage ?? 'Not connected.',
                          style: text.bodyMedium
                              ?.copyWith(color: cs.onErrorContainer),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          at == null
                              ? 'Nothing was read on this connection.'
                              : 'Values below are not live: last read at '
                                  '${_clock(at)}.',
                          style: text.bodySmall
                              ?.copyWith(color: cs.onErrorContainer),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context)
                          .popUntil((route) => route.isFirst),
                      child: const Text('Adapter list'),
                    ),
                    if (c.canReconnect)
                      FilledButton.icon(
                        onPressed: c.reconnect,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Reconnect'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
