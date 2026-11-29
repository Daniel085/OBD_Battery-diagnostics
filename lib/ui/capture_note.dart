/// Marking what the car was doing, on the spot: one tap writes a timestamped
/// note line into the session recording, so a capture can be lined up with
/// "highway", "DC plug-in" and the like afterwards instead of from memory.
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/app_controller.dart';
import '../transport/recording_source.dart';

/// Events worth marking on a drive or a charge, generic to any vehicle.
const captureNoteEvents = [
  'Highway',
  'Hard acceleration',
  'Hard braking / regen',
  'Stopped, in Ready',
  'Parked',
  'AC plug-in',
  'DC plug-in',
  'Unplugged',
];

/// The dashboard's "Note" button. Shown only while a session is being
/// recorded (never in demo mode, which is not recorded).
class CaptureNoteButton extends StatelessWidget {
  const CaptureNoteButton({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    if (c.recordingName == null) return const SizedBox.shrink();
    return FloatingActionButton.extended(
      tooltip: 'Add a note to the recording',
      icon: const Icon(Icons.edit_note),
      label: const Text('Note'),
      onPressed: () async {
        // The time is taken when the button is pressed, not when an event
        // is picked: that is the moment the user meant.
        final at = DateTime.now();
        final text = await showModalBottomSheet<String>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => const CaptureNoteSheet(),
        );
        if (text == null || text.trim().isEmpty || !context.mounted) return;
        c.captureNote('note: ${text.trim()}', at: at);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text(
                'Noted at ${Recording.clock(at).substring(0, 8)}: ${text.trim()}'),
            duration: const Duration(seconds: 2),
          ));
      },
    );
  }
}

/// Quick events plus a free-text line. Pops with the chosen text.
class CaptureNoteSheet extends StatefulWidget {
  const CaptureNoteSheet({super.key});

  @override
  State<CaptureNoteSheet> createState() => _CaptureNoteSheetState();
}

class _CaptureNoteSheetState extends State<CaptureNoteSheet> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    if (_text.text.trim().isEmpty) return;
    Navigator.of(context).pop(_text.text);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
          16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Mark what the car is doing',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('Saved in the recording with the time you tapped Note.',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in captureNoteEvents)
                ActionChip(
                  label: Text(e),
                  onPressed: () => Navigator.of(context).pop(e),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: 'Or type a note',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: 'Add note',
                icon: const Icon(Icons.check),
                onPressed: _submit,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
