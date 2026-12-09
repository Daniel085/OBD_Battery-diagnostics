import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';

import '../app/app_controller.dart';
import '../engine/battery_health.dart';
import 'report_pdf.dart';
import 'share_sheet.dart';

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  final _vinController = TextEditingController();

  Color _sevColor(BuildContext context, Severity s) {
    switch (s) {
      case Severity.ok:
        return Colors.green.shade700;
      case Severity.info:
        return Colors.blue.shade700;
      case Severity.warning:
        return Colors.orange.shade800;
      case Severity.critical:
        return Colors.red.shade800;
    }
  }

  Color _overallColor(OverallResult r) {
    switch (r) {
      case OverallResult.notAssessed:
        return Colors.grey.shade700;
      case OverallResult.ok:
        return _sevColor(context, Severity.ok);
      case OverallResult.info:
        return _sevColor(context, Severity.info);
      case OverallResult.warning:
        return _sevColor(context, Severity.warning);
      case OverallResult.critical:
        return _sevColor(context, Severity.critical);
    }
  }

  Widget _checkTile(HealthCheck check) {
    final (icon, color) = switch (check.status) {
      CheckStatus.passed => (Icons.check_circle, _sevColor(context, Severity.ok)),
      CheckStatus.concern => (Icons.error, _sevColor(context, check.severity!)),
      CheckStatus.notAssessed => (
          Icons.remove_circle_outline,
          Colors.grey.shade600
        ),
    };
    return ListTile(
      dense: true,
      leading: Icon(icon, size: 20, color: color),
      title: Text(check.title),
      subtitle: Text('${check.statusLabel}. ${check.detail}'),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The report is a snapshot taken when the screen opens; it is taken
    // again when the first readings arrive, not on every poll.
    final hasReadings =
        context.select<AppController, bool>((c) => c.latest.isNotEmpty);
    final c = context.read<AppController>();
    final vin = _vinController.text.trim();
    final report = c.buildReport(vin: vin.isEmpty ? null : vin);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Battery Health Report'),
        actions: [
          IconButton(
            tooltip: 'Print / save PDF',
            icon: const Icon(Icons.picture_as_pdf),
            // Nothing to export until something has been read.
            onPressed: !hasReadings
                ? null
                : () async {
                    final bytes = await buildReportPdf(report, units: c.units);
                    await Printing.layoutPdf(onLayout: (_) async => bytes);
                  },
          ),
          PopupMenuButton<String>(
            enabled: hasReadings,
            onSelected: (v) async {
              final text = v == 'json'
                  ? report.toJsonString()
                  : report.toReadingsCsv();
              await shareFrom(context,
                  text: text, subject: 'Battery report ${report.vehicle}');
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'csv', child: Text('Share CSV')),
              PopupMenuItem(value: 'json', child: Text('Share JSON')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _overallColor(report.overall),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Overall: ${report.overallLabel}',
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Text(report.overallSummary,
                    style: const TextStyle(color: Colors.white)),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (!hasReadings)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Nothing has been read from the vehicle yet. Connect and '
                'wait for the first values: the report is built from them, '
                'and it can be exported once there is something in it.',
              ),
            )
          else ...[
          Text('Readings as of ${report.asOfText}',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          TextField(
            controller: _vinController,
            decoration: const InputDecoration(
              labelText: 'VIN (optional, for the report)',
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 20),
          Text('Checks', style: Theme.of(context).textTheme.titleMedium),
          ...report.checks.map(_checkTile),
          const SizedBox(height: 12),
          Text('Metrics', style: Theme.of(context).textTheme.titleMedium),
          ...report.metrics.entries.map((e) => ListTile(
                dense: true,
                title: Text(report.metricLabel(e.key, units: c.units)),
                trailing: Text(report.metricText(e.key, units: c.units)),
              )),
          const SizedBox(height: 12),
          Text('Warnings', style: Theme.of(context).textTheme.titleMedium),
          ...report.warnings.map((w) => ListTile(
                leading: Icon(Icons.circle,
                    size: 12, color: _sevColor(context, w.severity)),
                title: Text(w.message),
                subtitle: Text(w.code),
              )),
          const SizedBox(height: 12),
          ExpansionTile(
            title: const Text('Raw JSON'),
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  const JsonEncoder.withIndent('  ').convert(report.toJson()),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ),
            ],
          ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _vinController.dispose();
    super.dispose();
  }
}
