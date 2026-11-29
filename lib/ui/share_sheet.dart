import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

/// Open the system share sheet for [text] and/or [files].
///
/// [context] should be the button that was tapped: its position is passed as
/// the sheet's anchor. iOS 26 presents the sheet as a popover on iPhone too,
/// and without an anchor the share silently did nothing. A failure is shown
/// as a snack bar instead of being lost.
Future<void> shareFrom(
  BuildContext context, {
  String? text,
  List<XFile>? files,
  String? subject,
}) async {
  final box = context.findRenderObject() as RenderBox?;
  final origin = box != null && box.hasSize
      ? box.localToGlobal(Offset.zero) & box.size
      : null;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await SharePlus.instance.share(ShareParams(
      text: text,
      files: files,
      subject: subject,
      sharePositionOrigin: origin,
    ));
  } on Object catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text('Could not share: $e')));
  }
}
