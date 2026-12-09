/// Battery health model + report generation.
///
/// Turns a snapshot of decoded [Reading]s into a structured [HealthReport] with
/// derived metrics (SOH, cell imbalance, temperature spread) and severity-graded
/// warnings. The report serialises to JSON and CSV here; PDF rendering lives in
/// the UI layer (it needs Flutter's `pdf` package) but consumes this same model.
///
/// Thresholds are conservative, documented defaults; they can be overridden per
/// vehicle. They are heuristics for surfacing concerns, not manufacturer specs.
///
/// The report lists every grading rule as a [HealthCheck]: whether it ran,
/// and if not, why. The overall result is [OverallResult.notAssessed], never
/// OK, when no rule ran. A value whose decoding is unconfirmed (unit marked
/// `?`) is shown as read and never graded.
library;

import 'dart:convert';

import 'diagnostics_client.dart';
import 'display_units.dart';

enum Severity { ok, info, warning, critical }

/// A report's overall result. [notAssessed] is not [ok]: it says that no
/// grading rule could run on the readings, so nothing is known either way.
enum OverallResult { notAssessed, ok, info, warning, critical }

enum CheckStatus { passed, concern, notAssessed }

/// Why a check did not grade anything.
enum NotAssessedReason {
  /// The vehicle's signal set has no such signal.
  noSignal,

  /// The signal set has the signal, but no value was read (or the signal set
  /// is not known and there is no value).
  notRead,

  /// A value was read, but its decoding is not confirmed on the vehicle
  /// (unit marked `?`).
  unconfirmed,

  /// The value only compares to the limit under conditions that did not
  /// hold (cell voltage spread under load).
  conditionsNotMet,
}

/// One grading rule of the report: what it looked at and what came of it.
class HealthCheck {
  final String id;
  final String title;
  final CheckStatus status;

  /// Set when [status] is [CheckStatus.concern].
  final Severity? severity;

  /// Set when [status] is [CheckStatus.notAssessed].
  final NotAssessedReason? reason;

  /// What was read and what it was compared to, in plain language.
  final String detail;

  const HealthCheck.passed(this.id, this.title, this.detail)
      : status = CheckStatus.passed,
        severity = null,
        reason = null;

  HealthCheck.concern(this.id, this.title, HealthWarning warning)
      : status = CheckStatus.concern,
        severity = warning.severity,
        reason = null,
        detail = warning.message;

  const HealthCheck.notAssessed(
      this.id, this.title, NotAssessedReason this.reason, this.detail)
      : status = CheckStatus.notAssessed,
        severity = null;

  /// True when the rule compared a value to its limit.
  bool get ran => status != CheckStatus.notAssessed;

  /// The outcome in a few words: `No concern`, `Check`,
  /// `Not assessed (unconfirmed reading)`.
  String get statusLabel => switch (status) {
        CheckStatus.passed => 'No concern',
        CheckStatus.concern =>
          severity == Severity.critical ? 'Critical' : 'Check',
        CheckStatus.notAssessed => 'Not assessed (${switch (reason!) {
            NotAssessedReason.noSignal => 'not available on this vehicle',
            NotAssessedReason.notRead => 'no value read',
            NotAssessedReason.unconfirmed => 'unconfirmed reading',
            NotAssessedReason.conditionsNotMet => 'conditions not met',
          }})',
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'status': status.name,
        if (severity != null) 'severity': severity!.name,
        if (reason != null) 'reason': reason!.name,
        'detail': detail,
      };
}

class HealthWarning {
  final Severity severity;
  final String code;
  final String message;
  const HealthWarning(this.severity, this.code, this.message);

  Map<String, dynamic> toJson() => {
        'severity': severity.name,
        'code': code,
        'message': message,
      };
}

/// A cycle count worked out from lifetime charge throughput.
class EquivalentCycles {
  final double cycles;

  /// The lifetime counter it was computed from.
  final Reading basis;

  /// The capacity it was divided by, and whether that came from the vehicle
  /// (true) or from the signal set's rated figure (false).
  final double capacityAh;
  final bool capacityReported;

  /// False while the counter's (or the reported capacity's) decoding is
  /// unverified.
  final bool confirmed;
  const EquivalentCycles({
    required this.cycles,
    required this.basis,
    required this.capacityAh,
    required this.capacityReported,
    required this.confirmed,
  });
}

/// Tunable thresholds for health heuristics.
class HealthThresholds {
  /// Cell imbalance (max-min) at rest above which we warn / flag critical (volts).
  final double cellImbalanceWarn;
  final double cellImbalanceCritical;

  /// Pack current (A, either direction) below which the pack counts as at
  /// rest. Cell voltages spread apart under load (weaker and colder cells sag
  /// more), so the imbalance limits above only mean something near rest.
  final double restCurrentAmps;

  /// Module temperature spread above which we warn (celsius).
  final double tempSpreadWarn;

  /// SOH below which we warn / flag critical (percent).
  final double sohWarn;
  final double sohCritical;

  const HealthThresholds({
    this.cellImbalanceWarn = 0.020,
    this.cellImbalanceCritical = 0.050,
    this.restCurrentAmps = 2.0,
    this.tempSpreadWarn = 10.0,
    this.sohWarn = 80.0,
    this.sohCritical = 70.0,
  });

  /// True when [amps] (pack current, either sign) is known and above the rest
  /// band. Unknown current is not "under load".
  bool isUnderLoad(double? amps) =>
      amps != null && amps.abs() >= restCurrentAmps;
}

class HealthReport {
  final String vehicle;
  final DateTime generatedAt;
  final String? vin;
  final Map<String, Reading> readings;
  final Map<String, double?> metrics;
  final List<HealthWarning> warnings;

  /// Every grading rule, whether it ran or not, in a fixed order.
  final List<HealthCheck> checks;

  /// When the newest and the oldest of [readings] were read; null with no
  /// readings. They differ when slow values are re-read less often.
  final DateTime? asOf;
  final DateTime? oldestReadingAt;

  /// Keys of [metrics] that come from a signal whose decoding has not been
  /// confirmed on the vehicle (unit marked `?`). Shown, never graded.
  final Set<String> unconfirmedMetrics;

  HealthReport({
    required this.vehicle,
    required this.generatedAt,
    this.vin,
    required this.readings,
    required this.metrics,
    required this.warnings,
    this.checks = const [],
    this.asOf,
    this.oldestReadingAt,
    this.unconfirmedMetrics = const {},
  });

  bool get hasReadings => readings.isNotEmpty;

  /// A metric's key as shown to a person: marked when it is unconfirmed.
  String metricLabel(String key, {DisplayUnits units = const DisplayUnits()}) {
    final shown = _isSpreadCelsius(key) &&
            units.temperature == TemperatureUnit.fahrenheit
        ? '${key.substring(0, key.length - 'celsius'.length)}fahrenheit'
        : key;
    final notes = [
      if (key == 'equivalent_full_cycles') 'computed by the app',
      if (unconfirmedMetrics.contains(key)) 'unconfirmed',
    ];
    return notes.isEmpty ? shown : '$shown (${notes.join(', ')})';
  }

  /// A temperature difference stored in Celsius (`temp_spread_celsius`).
  /// Shown in the display unit; the stored metric and exports stay Celsius.
  static bool _isSpreadCelsius(String key) => key.endsWith('_spread_celsius');

  /// A metric's value as text. Metrics measured in hours also get the
  /// duration in days or years: `8.9 years (78200 h)`. A temperature spread
  /// follows the display unit, scaled without the offset (a difference).
  String metricText(String key, {DisplayUnits units = const DisplayUnits()}) {
    var v = metrics[key];
    if (v == null) return '—';
    if (_isSpreadCelsius(key)) v = units.convertDelta('celsius', v);
    if (key.endsWith('_hours') && v.abs() >= 24) {
      final d = DisplayUnits.readableHours(v);
      return '${d.value.toStringAsFixed(1)} ${d.unit} (${v.round()} h)';
    }
    if (key.endsWith('_cycles')) return v.round().toString();
    return v.toStringAsFixed(3);
  }

  /// The overall result. A check that read a value outside its limit decides
  /// it. Otherwise it is [OverallResult.notAssessed] unless at least one
  /// check ran: OK is only ever said about checks that ran.
  OverallResult get overall {
    var worst = Severity.ok;
    for (final w in warnings) {
      if (w.severity.index > worst.index) worst = w.severity;
    }
    if (worst == Severity.critical) return OverallResult.critical;
    if (worst == Severity.warning) return OverallResult.warning;
    if (!checks.any((c) => c.ran)) return OverallResult.notAssessed;
    return worst == Severity.info ? OverallResult.info : OverallResult.ok;
  }

  /// [overall] as the word shown to a person.
  String get overallLabel => switch (overall) {
        OverallResult.notAssessed => 'Not assessed',
        OverallResult.ok => 'OK',
        OverallResult.info => 'See notes',
        OverallResult.warning => 'Check',
        OverallResult.critical => 'Critical',
      };

  /// One sentence on what [overall] rests on. It describes the checks, not
  /// the battery.
  String get overallSummary {
    final ran = checks.where((c) => c.ran).length;
    final found = checks.where((c) => c.status == CheckStatus.concern).length;
    final of = '$ran of ${checks.length} checks';
    return switch (overall) {
      OverallResult.notAssessed => hasReadings
          ? 'None of the ${checks.length} checks could run on these '
              'readings, so nothing was assessed. The list of checks says why.'
          : 'No readings yet, so nothing was assessed.',
      OverallResult.ok => 'No concern in the $of that ran.',
      OverallResult.info => 'No concern in the $of that ran. See the notes.',
      OverallResult.warning ||
      OverallResult.critical =>
        '$found of the $ran checks that ran read a value outside the limit '
            'used here.',
    };
  }

  /// A time as local wall-clock text with its UTC offset:
  /// `2026-12-08 14:05 (UTC-08:00)`.
  static String localTime(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    final l = t.toLocal();
    final off = l.timeZoneOffset;
    final m = off.inMinutes.abs();
    return '${l.year}-${two(l.month)}-${two(l.day)} '
        '${two(l.hour)}:${two(l.minute)} '
        '(UTC${off.isNegative ? '-' : '+'}${two(m ~/ 60)}:${two(m % 60)})';
  }

  /// When the readings were taken, in local time: the report's "as of".
  String get asOfText {
    final newest = asOf, oldest = oldestReadingAt;
    if (newest == null) return 'no readings yet';
    final text = localTime(newest);
    if (oldest == null || newest.difference(oldest).inSeconds < 60) {
      return text;
    }
    return '$text; the oldest value was read ${localTime(oldest)}';
  }

  Map<String, dynamic> toJson() => {
        'vehicle': vehicle,
        'generatedAt': generatedAt.toUtc().toIso8601String(),
        if (vin != null) 'vin': vin,
        if (asOf != null) 'asOf': asOf!.toUtc().toIso8601String(),
        if (oldestReadingAt != null)
          'oldestReadingAt': oldestReadingAt!.toUtc().toIso8601String(),
        'overall': overall.name,
        // Older consumers read this key. It carries the same word, so a
        // report where nothing was assessed no longer reads `ok` here.
        'overallSeverity': overall.name,
        'overallSummary': overallSummary,
        'checks': checks.map((c) => c.toJson()).toList(),
        'readings': {
          for (final e in readings.entries)
            e.key: {
              'name': e.value.signal.name,
              'value': e.value.value,
              'unit': e.value.unit,
              'group': e.value.signal.group,
            }
        },
        'metrics': metrics,
        if (unconfirmedMetrics.isNotEmpty)
          'unconfirmedMetrics': unconfirmedMetrics.toList(),
        'warnings': warnings.map((w) => w.toJson()).toList(),
      };

  String toJsonString({bool pretty = true}) => pretty
      ? const JsonEncoder.withIndent('  ').convert(toJson())
      : jsonEncode(toJson());

  /// Flat CSV of every reading: id,name,value,unit,group.
  String toReadingsCsv() {
    final rows = <String>['signal_id,name,value,unit,group'];
    for (final e in readings.entries) {
      final r = e.value;
      rows.add([
        e.key,
        _csv(r.signal.name),
        r.value.toString(),
        r.unit,
        r.signal.group ?? '',
      ].join(','));
    }
    return rows.join('\n');
  }
}

class BatteryHealthAnalyzer {
  /// Ageing, lifetime and 12 V battery signals copied into the report's
  /// metrics when a vehicle provides them (signal id -> metric key). Reported, not graded:
  /// there are no agreed limits for them yet.
  static const reportedSignals = {
    'HVBAT_SOH_RESISTANCE': 'resistance_soh_percent',
    'HVBAT_ISOLATION': 'isolation_resistance_kohm',
    'HVBAT_HV_ON_HOURS': 'hv_on_hours',
    'HVBAT_AGE_HOURS': 'battery_age_hours',
    'HVBAT_CONTACTOR_CYCLES': 'contactor_cycles',
    'HVBAT_CONTACTOR_CYCLES_LOAD': 'contactor_cycles_under_load',
    'HVBAT_AH_CHARGED': 'lifetime_charge_in_ah',
    'HVBAT_AH_DISCHARGED': 'lifetime_charge_out_ah',
    'LVBAT_SOC_PARK': 'aux_12v_soc_at_park_percent',
    'LVBAT_TOPUP_SOC_START': 'aux_12v_soc_before_topup_percent',
    'LVBAT_TOPUP_SOC_END': 'aux_12v_soc_after_topup_percent',
    'LVBAT_TOPUP_KM': 'aux_12v_last_topup_km',
    'LVBAT_SOC': 'aux_12v_soc_percent',
    'LVBAT_VOLTAGE': 'aux_12v_voltage',
    'LVBAT_AGE_HOURS': 'aux_12v_age_hours',
    'HVBAT_CAPACITY_AH': 'reported_capacity_ah',
  };

  /// Equivalent full cycles = lifetime charge throughput / capacity, or
  /// null when the vehicle gives no lifetime counter or no capacity.
  /// Capacity is the signal set's rated figure ([ratedAh]) or, failing
  /// that, the capacity the vehicle itself reports (`HVBAT_CAPACITY_AH`).
  static EquivalentCycles? equivalentFullCycles(
      Map<String, Reading> readings, double? ratedAh) {
    final reported = readings['HVBAT_CAPACITY_AH'];
    final fromSet = ratedAh != null && ratedAh > 0;
    final capacity = fromSet ? ratedAh : reported?.value;
    if (capacity == null || capacity <= 0) return null;
    final out = readings['HVBAT_AH_DISCHARGED'];
    final into = readings['HVBAT_AH_CHARGED'];
    bool sure(Reading? r) => r != null && !r.unit.endsWith('?');
    final basis = sure(out) ? out : (sure(into) ? into : (out ?? into));
    if (basis == null) return null;
    return EquivalentCycles(
      cycles: basis.value / capacity,
      basis: basis,
      capacityAh: capacity,
      capacityReported: !fromSet,
      confirmed: sure(basis) && (fromSet || sure(reported)),
    );
  }

  /// Signal ids carrying one battery module's defect code (0 = none).
  static final moduleDefectId = RegExp(r'^HVBAT_MODULE_(\d+)_DEFECT$');

  final HealthThresholds thresholds;
  const BatteryHealthAnalyzer({this.thresholds = const HealthThresholds()});

  /// Build a report from a snapshot of readings keyed by signal id.
  ///
  /// Recognised signal ids (vehicle-agnostic where possible):
  ///   HVBAT_SOH, HVBAT_SOC, HVBAT_VOLTAGE, HVBAT_CURRENT,
  ///   HVBAT_CELL_V_MIN/MAX/AVG, HVBAT_CELLTEMP_MIN/MAX,
  ///   HVBAT_MODULE_<n>_DEFECT, and the report-only ids in [reportedSignals].
  HealthReport analyze({
    required String vehicle,
    required Map<String, Reading> readings,
    String? vin,
    DateTime? now,
    /// Externally measured metrics (e.g. the charge-session capacity test's
    /// measured_soh_percent) merged into the report's metrics map.
    Map<String, double?> extraMetrics = const {},
    /// Units for the human-readable warning text only; metrics and
    /// thresholds stay in the signal set's units.
    DisplayUnits units = const DisplayUnits(),
    /// The pack's rated capacity (signal set `pack.ratedAh`), for the
    /// equivalent-full-cycle count.
    double? ratedAh,
    /// Ids of every signal the vehicle's signal set defines. With it a check
    /// that has no value can tell "this vehicle has no such signal" from
    /// "not read"; without it, it says "not read".
    Set<String>? signalIds,
  }) {
    final metrics = <String, double?>{...extraMetrics};
    final warnings = <HealthWarning>[];

    double? val(String id) => readings[id]?.value;
    bool guessed(Iterable<String> ids) =>
        ids.any((id) => readings[id]?.unit.endsWith('?') ?? false);

    // A check with no value to look at.
    HealthCheck missing(String id, String title, String what,
        {required bool inSignalSet}) {
      return signalIds != null && !inSignalSet
          ? HealthCheck.notAssessed(id, title, NotAssessedReason.noSignal,
              "This vehicle's signal set has no $what.")
          : HealthCheck.notAssessed(id, title, NotAssessedReason.notRead,
              'Not read: $what.');
    }

    bool inSet(Iterable<String> ids) =>
        signalIds != null && ids.every(signalIds.contains);
    const notGraded = 'but the decoding of this reading is not confirmed on '
        'this vehicle, so it is not compared to a limit.';

    final soh = val('HVBAT_SOH');
    metrics['soh_percent'] = soh;

    final cellMin = val('HVBAT_CELL_V_MIN');
    final cellMax = val('HVBAT_CELL_V_MAX');
    double? imbalance;
    if (cellMin != null && cellMax != null) {
      imbalance = cellMax - cellMin;
      metrics['cell_imbalance_volts'] = imbalance;
    }

    final tMin = val('HVBAT_CELLTEMP_MIN');
    final tMax = val('HVBAT_CELLTEMP_MAX');
    double? tempSpread;
    if (tMin != null && tMax != null) {
      tempSpread = tMax - tMin;
      metrics['temp_spread_celsius'] = tempSpread;
    }

    final unconfirmed = <String>{};
    for (final e in reportedSignals.entries) {
      final r = readings[e.key];
      if (r == null) continue;
      metrics[e.value] = r.value;
      if (r.unit.endsWith('?')) unconfirmed.add(e.value);
    }

    // Equivalent full cycles: lifetime charge throughput over the rated
    // capacity. Discharge is the conventional side; the charge side is used
    // when it is the one whose decoding is confirmed. Throughput includes
    // regen, so this is wear, not a count of plug-in charges.
    final cycles = equivalentFullCycles(readings, ratedAh);
    if (cycles != null) {
      const key = 'equivalent_full_cycles';
      metrics[key] = cycles.cycles;
      if (!cycles.confirmed) unconfirmed.add(key);
    }

    // Per-module defect codes (0 = none). A non-zero code is reported; it
    // only counts as a warning once the vehicle's decoding is confirmed.
    final moduleCodes = <int, Reading>{
      for (final r in readings.values)
        if (moduleDefectId.firstMatch(r.signal.id) case final m?)
          int.parse(m.group(1)!): r,
    };
    const moduleTitle = 'Battery module defect codes';
    late final HealthCheck moduleCheck;
    if (moduleCodes.isNotEmpty) {
      const key = 'modules_reporting_defect';
      final bad = moduleCodes.keys.where((n) => moduleCodes[n]!.value != 0)
          .toList()
        ..sort();
      metrics[key] = bad.length.toDouble();
      final unsure = moduleCodes.values.any((r) => r.unit.endsWith('?'));
      if (unsure) unconfirmed.add(key);
      for (final n in bad) {
        final code = moduleCodes[n]!.value.round();
        warnings.add(HealthWarning(
            unsure ? Severity.info : Severity.warning,
            'MODULE_DEFECT',
            'Battery module $n reports defect code $code.'
                '${unsure ? ' This reading is not confirmed on this vehicle; check it with a second tool.' : ''}'));
      }
      final read = '${moduleCodes.length} modules read, ${bad.length} with a '
          'non-zero code';
      moduleCheck = unsure
          ? HealthCheck.notAssessed('module_defects', moduleTitle,
              NotAssessedReason.unconfirmed, '$read, $notGraded')
          : bad.isEmpty
              ? HealthCheck.passed('module_defects', moduleTitle,
                  'All ${moduleCodes.length} modules read code 0 (none).')
              : HealthCheck.concern(
                  'module_defects',
                  moduleTitle,
                  HealthWarning(Severity.warning, 'MODULE_DEFECT',
                      '$read (module ${bad.join(', ')}).'));
    } else {
      moduleCheck = missing(
          'module_defects', moduleTitle, 'per-module defect codes',
          inSignalSet: signalIds?.any(moduleDefectId.hasMatch) ?? false);
    }

    // SOH grading: only a confirmed reading is compared to the limits.
    const sohTitle = 'State of health reported by the vehicle';
    late final HealthCheck sohCheck;
    if (soh == null) {
      sohCheck = missing('reported_soh', sohTitle, 'state-of-health reading',
          inSignalSet: inSet(['HVBAT_SOH']));
    } else if (guessed(['HVBAT_SOH'])) {
      unconfirmed.add('soh_percent');
      sohCheck = HealthCheck.notAssessed('reported_soh', sohTitle,
          NotAssessedReason.unconfirmed,
          'Read ${soh.toStringAsFixed(1)} %, $notGraded');
    } else if (soh < thresholds.sohWarn) {
      final critical = soh < thresholds.sohCritical;
      final w = critical
          ? HealthWarning(Severity.critical, 'SOH_CRITICAL',
              'State of health ${soh.toStringAsFixed(1)}% is below ${thresholds.sohCritical}%.')
          : HealthWarning(Severity.warning, 'SOH_LOW',
              'State of health ${soh.toStringAsFixed(1)}% is below ${thresholds.sohWarn}%.');
      warnings.add(w);
      sohCheck = HealthCheck.concern('reported_soh', sohTitle, w);
    } else {
      sohCheck = HealthCheck.passed('reported_soh', sohTitle,
          'Read ${soh.toStringAsFixed(1)} %, not below the '
          '${_plain(thresholds.sohWarn)} % limit used here.');
    }

    // Cell imbalance grading: only near rest. Under load the spread is not
    // comparable to the limits, so it is reported but never graded. With no
    // current signal the load is unknown and the spread is graded as read.
    final amps = val('HVBAT_CURRENT');
    final underLoad = thresholds.isUnderLoad(amps);
    if (amps != null) metrics['pack_current_amps'] = amps;
    const cellTitle = 'Cell voltage spread (highest minus lowest cell)';
    const cellIds = ['HVBAT_CELL_V_MIN', 'HVBAT_CELL_V_MAX'];
    late final HealthCheck cellCheck;
    if (imbalance == null) {
      cellCheck = missing('cell_voltage_spread', cellTitle,
          'lowest and highest cell voltage', inSignalSet: inSet(cellIds));
    } else {
      final mv = (imbalance * 1000).toStringAsFixed(1);
      final rest = thresholds.restCurrentAmps.toStringAsFixed(0);
      HealthCheck concern(HealthWarning w) {
        warnings.add(w);
        return HealthCheck.concern('cell_voltage_spread', cellTitle, w);
      }

      if (guessed(cellIds)) {
        unconfirmed.add('cell_imbalance_volts');
        cellCheck = HealthCheck.notAssessed('cell_voltage_spread', cellTitle,
            NotAssessedReason.unconfirmed, 'Read $mv mV, $notGraded');
      } else if (underLoad) {
        final load = '${amps!.abs().toStringAsFixed(1)} A';
        if (imbalance >= thresholds.cellImbalanceWarn) {
          warnings.add(HealthWarning(
              Severity.info,
              'CELL_IMBALANCE_UNDER_LOAD',
              'Cell voltage spread $mv mV was read under load '
                  '($load), where cells always '
                  'spread apart. It is only graded near rest (under '
                  '$rest A): '
                  'check again with the car idle.'));
        }
        cellCheck = HealthCheck.notAssessed(
            'cell_voltage_spread',
            cellTitle,
            NotAssessedReason.conditionsNotMet,
            'Read $mv mV at $load. Cells spread apart under load, so the '
                'spread is only compared to a limit near rest (under $rest A).');
      } else if (imbalance >= thresholds.cellImbalanceCritical) {
        cellCheck = concern(HealthWarning(Severity.critical,
            'CELL_IMBALANCE_HIGH',
            'Cell voltage spread $mv mV is at or above the '
                '${_plain(thresholds.cellImbalanceCritical * 1000)} mV limit '
                'used here. A spread this wide can come from a weak cell or '
                'module.'));
      } else if (imbalance >= thresholds.cellImbalanceWarn) {
        cellCheck = concern(HealthWarning(Severity.warning, 'CELL_IMBALANCE',
            'Cell voltage spread $mv mV is at or above the '
                '${_plain(thresholds.cellImbalanceWarn * 1000)} mV limit used '
                'here.'));
      } else {
        cellCheck = HealthCheck.passed(
            'cell_voltage_spread',
            cellTitle,
            'Read $mv mV, under the '
                '${_plain(thresholds.cellImbalanceWarn * 1000)} mV limit used '
                'here'
                '${amps == null ? '. Pack current was not read, so it is not known whether the car was at rest.' : ', near rest (${amps.abs().toStringAsFixed(1)} A).'}');
      }
    }

    // Temperature spread grading.
    const tempTitle = 'Battery temperature spread (warmest minus coolest)';
    const tempIds = ['HVBAT_CELLTEMP_MIN', 'HVBAT_CELLTEMP_MAX'];
    late final HealthCheck tempCheck;
    if (tempSpread == null) {
      tempCheck = missing('temperature_spread', tempTitle,
          'lowest and highest cell temperature', inSignalSet: inSet(tempIds));
    } else {
      String shown(double celsius) =>
          '${units.convertDelta('celsius', celsius).toStringAsFixed(1)} '
          '${units.symbolFor('celsius')}';
      if (guessed(tempIds)) {
        unconfirmed.add('temp_spread_celsius');
        tempCheck = HealthCheck.notAssessed('temperature_spread', tempTitle,
            NotAssessedReason.unconfirmed,
            'Read ${shown(tempSpread)}, $notGraded');
      } else if (tempSpread >= thresholds.tempSpreadWarn) {
        final w = HealthWarning(Severity.warning, 'TEMP_SPREAD',
            'Module temperature spread ${shown(tempSpread)} is at or above '
            'the ${shown(thresholds.tempSpreadWarn)} limit used here.');
        warnings.add(w);
        tempCheck = HealthCheck.concern('temperature_spread', tempTitle, w);
      } else {
        tempCheck = HealthCheck.passed('temperature_spread', tempTitle,
            'Read ${shown(tempSpread)}, under the '
            '${shown(thresholds.tempSpreadWarn)} limit used here.');
      }
    }

    DateTime? newest, oldest;
    for (final r in readings.values) {
      if (newest == null || r.timestamp.isAfter(newest)) newest = r.timestamp;
      if (oldest == null || r.timestamp.isBefore(oldest)) oldest = r.timestamp;
    }

    final report = HealthReport(
      vehicle: vehicle,
      generatedAt: now ?? DateTime.now(),
      vin: vin,
      readings: readings,
      metrics: metrics,
      warnings: warnings,
      checks: [sohCheck, cellCheck, tempCheck, moduleCheck],
      asOf: newest,
      oldestReadingAt: oldest,
      unconfirmedMetrics: unconfirmed,
    );
    // The closing line states what the result rests on. It is the summary,
    // not a finding, so it is added once the result is known.
    switch (report.overall) {
      case OverallResult.ok:
        warnings.add(HealthWarning(Severity.ok, 'OK', report.overallSummary));
      case OverallResult.notAssessed:
        warnings.add(HealthWarning(
            Severity.info, 'NOT_ASSESSED', report.overallSummary));
      case OverallResult.info:
      case OverallResult.warning:
      case OverallResult.critical:
        break;
    }
    return report;
  }
}

/// A limit as text: `80`, not `80.0`; `12.5` stays.
String _plain(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

String _csv(String s) =>
    s.contains(',') || s.contains('"') ? '"${s.replaceAll('"', '""')}"' : s;
