import 'dart:convert';
import 'dart:io';

import 'package:obd_battery_diagnostics/engine/battery_health.dart';
import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/display_units.dart';
import 'package:obd_battery_diagnostics/engine/logging.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:test/test.dart';

Reading _r(String id, String name, double v, String unit, [String? group]) =>
    Reading(
      Signal(id: id, name: name, group: group, fmt: SignalFormat(len: 16, unit: unit)),
      v,
      DateTime.utc(2026, 1, 1),
    );

void main() {
  const analyzer = BatteryHealthAnalyzer();
  final at = DateTime.utc(2026, 1, 1);

  group('BatteryHealthAnalyzer', () {
    test('healthy pack yields OK', () {
      final readings = {
        'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 94, 'percent', 'summary'),
        'HVBAT_CELL_V_MIN': _r('HVBAT_CELL_V_MIN', 'min', 3.900, 'volts', 'cells'),
        'HVBAT_CELL_V_MAX': _r('HVBAT_CELL_V_MAX', 'max', 3.908, 'volts', 'cells'),
        'HVBAT_CELLTEMP_MIN': _r('HVBAT_CELLTEMP_MIN', 'tmin', 22, 'celsius', 'temperature'),
        'HVBAT_CELLTEMP_MAX': _r('HVBAT_CELLTEMP_MAX', 'tmax', 25, 'celsius', 'temperature'),
      };
      final report = analyzer.analyze(vehicle: 'BMW-330e-2018', readings: readings, now: at);
      expect(report.overall, OverallResult.ok);
      expect(report.metrics['cell_imbalance_volts'], closeTo(0.008, 1e-9));
      expect(report.metrics['temp_spread_celsius'], closeTo(3.0, 1e-9));
    });

    test('low SOH warns, very low SOH is critical', () {
      final warn = analyzer.analyze(
        vehicle: 'v',
        readings: {'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 78, 'percent')},
        now: at,
      );
      expect(warn.overall, OverallResult.warning);

      final crit = analyzer.analyze(
        vehicle: 'v',
        readings: {'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 65, 'percent')},
        now: at,
      );
      expect(crit.overall, OverallResult.critical);
      expect(crit.warnings.any((w) => w.code == 'SOH_CRITICAL'), isTrue);
    });

    test('large cell imbalance is critical', () {
      final report = analyzer.analyze(
        vehicle: 'v',
        readings: {
          'HVBAT_CELL_V_MIN': _r('HVBAT_CELL_V_MIN', 'min', 3.60, 'volts'),
          'HVBAT_CELL_V_MAX': _r('HVBAT_CELL_V_MAX', 'max', 3.66, 'volts'),
        },
        now: at,
      );
      expect(report.overall, OverallResult.critical);
      expect(report.metrics['cell_imbalance_volts'], closeTo(0.06, 1e-9));
    });

    group('cell imbalance is graded only near rest', () {
      // The 2026-11-14 BMW read: 79 mV spread while drawing 12.5 A in Drive.
      Map<String, Reading> pack(double? amps) => {
            'HVBAT_CELL_V_MIN': _r('HVBAT_CELL_V_MIN', 'min', 3.473, 'volts'),
            'HVBAT_CELL_V_MAX': _r('HVBAT_CELL_V_MAX', 'max', 3.552, 'volts'),
            if (amps != null)
              'HVBAT_CURRENT': _r('HVBAT_CURRENT', 'I', amps, 'amps'),
          };
      HealthReport run(double? amps) =>
          analyzer.analyze(vehicle: 'v', readings: pack(amps), now: at);

      test('under load, either direction: reported, not graded', () {
        for (final amps in [12.5, -12.5, 2.0]) {
          final r = run(amps);
          // The only gradable value was read under load, so no check ran:
          // not assessed, with the note about the spread.
          expect(r.overall, OverallResult.notAssessed, reason: '$amps A');
          expect(r.warnings.map((w) => w.code),
              ['CELL_IMBALANCE_UNDER_LOAD', 'NOT_ASSESSED']);
          final w = r.warnings.first;
          final check =
              r.checks.singleWhere((c) => c.id == 'cell_voltage_spread');
          expect(check.reason, NotAssessedReason.conditionsNotMet);
          expect(check.detail, contains('79.0 mV'));
          expect(w.message, contains('79.0 mV'));
          expect(w.message, contains('${amps.abs().toStringAsFixed(1)} A'));
          // The measurement itself is still in the report.
          expect(r.metrics['cell_imbalance_volts'], closeTo(0.079, 1e-9));
          expect(r.metrics['pack_current_amps'], amps);
        }
      });

      test('near rest: the same spread is critical', () {
        for (final amps in [0.0, 1.5, -1.9]) {
          final r = run(amps);
          expect(r.overall, OverallResult.critical, reason: '$amps A');
          expect(r.warnings.single.code, 'CELL_IMBALANCE_HIGH');
        }
      });

      test('no current signal: load unknown, graded as read', () {
        final r = run(null);
        expect(r.overall, OverallResult.critical);
        expect(r.metrics.containsKey('pack_current_amps'), isFalse);
      });

      test('a healthy spread under load says nothing', () {
        final r = analyzer.analyze(vehicle: 'v', now: at, readings: {
          'HVBAT_CELL_V_MIN': _r('HVBAT_CELL_V_MIN', 'min', 3.646, 'volts'),
          'HVBAT_CELL_V_MAX': _r('HVBAT_CELL_V_MAX', 'max', 3.656, 'volts'),
          'HVBAT_CURRENT': _r('HVBAT_CURRENT', 'I', -11.0, 'amps'),
        });
        // Nothing to note, and nothing graded either: not OK.
        expect(r.overall, OverallResult.notAssessed);
        expect(r.warnings.single.code, 'NOT_ASSESSED');
      });

      test('with another check passing, the note makes it "See notes"', () {
        final r = analyzer.analyze(vehicle: 'v', now: at, readings: {
          ...pack(12.5),
          'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 94, 'percent'),
        });
        expect(r.overall, OverallResult.info);
        expect(r.overallLabel, 'See notes');
        expect(r.warnings.single.code, 'CELL_IMBALANCE_UNDER_LOAD');
      });
    });

    test('temperature warning text follows the display unit', () {
      final readings = {
        'HVBAT_CELLTEMP_MIN':
            _r('HVBAT_CELLTEMP_MIN', 'tmin', 20, 'celsius', 'temperature'),
        'HVBAT_CELLTEMP_MAX':
            _r('HVBAT_CELLTEMP_MAX', 'tmax', 35, 'celsius', 'temperature'),
      };
      final c = analyzer.analyze(vehicle: 'x', readings: readings, now: at);
      final f = analyzer.analyze(
          vehicle: 'x',
          readings: readings,
          now: at,
          units: const DisplayUnits(temperature: TemperatureUnit.fahrenheit));
      String msg(HealthReport r) =>
          r.warnings.singleWhere((w) => w.code == 'TEMP_SPREAD').message;
      expect(msg(c), contains('15.0 °C'));
      // A 15 °C spread is 27 °F: scaled, no +32 offset.
      expect(msg(f), contains('27.0 °F'));
      // Same verdict and the same Celsius metric either way.
      expect(f.overall, c.overall);
      expect(f.metrics['temp_spread_celsius'], 15);
      // The metric row follows the display unit; the stored value does not.
      const fahrenheit = DisplayUnits(temperature: TemperatureUnit.fahrenheit);
      expect(c.metricLabel('temp_spread_celsius'), 'temp_spread_celsius');
      expect(c.metricText('temp_spread_celsius'), '15.000');
      expect(f.metricLabel('temp_spread_celsius', units: fahrenheit),
          'temp_spread_fahrenheit');
      expect(f.metricText('temp_spread_celsius', units: fahrenheit), '27.000');
    });

    test('ageing and lifetime signals are reported, marked, not graded', () {
      final report = analyzer.analyze(
        vehicle: 'BMW-330e-2018',
        readings: {
          'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 94, 'percent'),
          'HVBAT_SOH_RESISTANCE':
              _r('HVBAT_SOH_RESISTANCE', 'r', 62.8, 'percent?', 'health'),
          'HVBAT_ISOLATION':
              _r('HVBAT_ISOLATION', 'iso', 2000, 'kiloohms?', 'health'),
          // A confirmed one (plain unit) is not marked.
          'HVBAT_HV_ON_HOURS':
              _r('HVBAT_HV_ON_HOURS', 'h', 10594, 'hours', 'health'),
        },
        now: at,
      );
      expect(report.metrics['resistance_soh_percent'], 62.8);
      expect(report.metrics['isolation_resistance_kohm'], 2000);
      expect(report.metrics['hv_on_hours'], 10594);
      expect(report.metrics.containsKey('contactor_cycles'), isFalse);
      expect(report.unconfirmedMetrics,
          {'resistance_soh_percent', 'isolation_resistance_kohm'});
      expect(report.metricLabel('resistance_soh_percent'),
          'resistance_soh_percent (unconfirmed)');
      expect(report.metricLabel('hv_on_hours'), 'hv_on_hours');
      // A 62.8 % resistance figure does not change the verdict.
      expect(report.overall, OverallResult.ok);
      final json = jsonDecode(report.toJsonString()) as Map<String, dynamic>;
      expect(json['unconfirmedMetrics'],
          ['resistance_soh_percent', 'isolation_resistance_kohm']);
    });

    test('equivalent full cycles from lifetime charge and rated capacity', () {
      Reading ah(String id, double v, String unit) =>
          _r(id, id, v, unit, 'health');
      HealthReport run(Map<String, Reading> r, {double? rated = 26}) =>
          analyzer.analyze(
              vehicle: 'BMW-330e-2018', readings: r, now: at, ratedAh: rated);

      // Charge side confirmed, discharge side not: the confirmed one counts.
      final mixed = run({
        'HVBAT_AH_CHARGED': ah('HVBAT_AH_CHARGED', 34048.86, 'amp_hours'),
        'HVBAT_AH_DISCHARGED':
            ah('HVBAT_AH_DISCHARGED', 33173.13, 'amp_hours?'),
      });
      expect(mixed.metrics['equivalent_full_cycles'], closeTo(1309.6, 0.1));
      expect(mixed.unconfirmedMetrics, {'lifetime_charge_out_ah'});
      expect(mixed.metricText('equivalent_full_cycles'), '1310');

      // Both confirmed: discharge, the conventional side.
      final both = run({
        'HVBAT_AH_CHARGED': ah('HVBAT_AH_CHARGED', 34048.86, 'amp_hours'),
        'HVBAT_AH_DISCHARGED': ah('HVBAT_AH_DISCHARGED', 33173.13, 'amp_hours'),
      });
      expect(both.metrics['equivalent_full_cycles'], closeTo(1275.9, 0.1));

      // Only an unconfirmed counter: computed, and marked.
      final unsure = run({
        'HVBAT_AH_DISCHARGED':
            ah('HVBAT_AH_DISCHARGED', 33173.13, 'amp_hours?'),
      });
      expect(unsure.unconfirmedMetrics, contains('equivalent_full_cycles'));

      // No rated capacity in the signal set: no cycle count.
      final none = run({
        'HVBAT_AH_CHARGED': ah('HVBAT_AH_CHARGED', 34048.86, 'amp_hours'),
      }, rated: null);
      expect(none.metrics.containsKey('equivalent_full_cycles'), isFalse);
    });

    test('hour metrics also read as days or years', () {
      final report = analyzer.analyze(
        vehicle: 'BMW-330e-2018',
        readings: {
          'HVBAT_AGE_HOURS': _r('HVBAT_AGE_HOURS', 'age', 78200, 'hours'),
          'HVBAT_HV_ON_HOURS': _r('HVBAT_HV_ON_HOURS', 'on', 10600, 'hours'),
        },
        now: at,
      );
      expect(report.metricText('battery_age_hours'), '8.9 years (78200 h)');
      expect(report.metricText('hv_on_hours'), '1.2 years (10600 h)');
      expect(report.metrics['battery_age_hours'], 78200); // data stays in hours
    });

    test('module defect codes: counted, a non-zero one is called out', () {
      Map<String, Reading> modules(List<int> codes, String unit) => {
            'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 94, 'percent'),
            for (var i = 0; i < codes.length; i++)
              'HVBAT_MODULE_${i + 1}_DEFECT': _r('HVBAT_MODULE_${i + 1}_DEFECT',
                  'Module ${i + 1}', codes[i].toDouble(), unit, 'modules'),
          };
      final clean = analyzer.analyze(
          vehicle: 'BMW-330e-2018',
          readings: modules([0, 0, 0, 0, 0], 'code?'),
          now: at);
      expect(clean.metrics['modules_reporting_defect'], 0);
      expect(clean.unconfirmedMetrics, {'modules_reporting_defect'});
      expect(clean.warnings.single.code, 'OK');

      // Unconfirmed decoding: mentioned, but not a warning.
      final unsure = analyzer.analyze(
          vehicle: 'BMW-330e-2018',
          readings: modules([0, 0, 7, 0, 0], 'code?'),
          now: at);
      expect(unsure.metrics['modules_reporting_defect'], 1);
      expect(unsure.overall, OverallResult.info);
      expect(unsure.warnings.single.code, 'MODULE_DEFECT');
      expect(unsure.warnings.single.message, contains('module 3'));
      expect(unsure.warnings.single.message, contains('code 7'));
      expect(unsure.warnings.single.message, contains('not confirmed'));

      // Confirmed decoding: a warning for each module.
      final sure = analyzer.analyze(
          vehicle: 'X', readings: modules([1, 0, 0, 0, 2], 'code'), now: at);
      expect(sure.metrics['modules_reporting_defect'], 2);
      expect(sure.unconfirmedMetrics, isEmpty);
      expect(sure.overall, OverallResult.warning);
      expect(sure.warnings, hasLength(2));
    });

    test('serialises to JSON and CSV', () {
      final report = analyzer.analyze(
        vehicle: 'BMW-330e-2018',
        vin: 'WBA00000000000000',
        readings: {'HVBAT_SOC': _r('HVBAT_SOC', 'SOC', 61.5, 'percent', 'summary')},
        now: at,
      );
      final json = jsonDecode(report.toJsonString()) as Map<String, dynamic>;
      expect(json['vehicle'], 'BMW-330e-2018');
      expect(json['vin'], 'WBA00000000000000');
      expect((json['readings'] as Map)['HVBAT_SOC'], isNotNull);

      final csv = report.toReadingsCsv();
      expect(csv.split('\n').first, 'signal_id,name,value,unit,group');
      expect(csv, contains('HVBAT_SOC'));
    });
  });

  group('what was and was not assessed', () {
    // Every signal of a bundled signal set as a reading with [value], except
    // where [values] gives one. Units (and so the `?` marks) are the set's.
    SignalSet bundled(String path) =>
        SignalSet.parse(File(path).readAsStringSync());
    Map<String, Reading> readAll(SignalSet set,
            {double value = 0, Map<String, double> values = const {}}) =>
        {
          for (final s in set.signalsById.values)
            s.id: Reading(s, values[s.id] ?? value, at),
        };
    HealthReport run(SignalSet set, Map<String, Reading> readings) =>
        analyzer.analyze(
            vehicle: set.vehicle,
            readings: readings,
            now: at,
            signalIds: set.signalsById.keys.toSet());
    HealthCheck check(HealthReport r, String id) =>
        r.checks.singleWhere((c) => c.id == id);
    const ids = [
      'reported_soh',
      'cell_voltage_spread',
      'temperature_spread',
      'module_defects',
    ];

    test('no readings: not assessed, every check listed as not read', () {
      final r = analyzer.analyze(vehicle: 'v', readings: {}, now: at);
      expect(r.overall, OverallResult.notAssessed);
      expect(r.hasReadings, isFalse);
      expect(r.asOf, isNull);
      expect(r.asOfText, 'no readings yet');
      expect(r.overallSummary, 'No readings yet, so nothing was assessed.');
      expect(r.checks.map((c) => c.id), ids);
      expect(r.checks.map((c) => c.reason),
          everyElement(NotAssessedReason.notRead));
    });

    test('Lyriq v03 has nothing gradable: not assessed, not OK', () {
      final set = bundled('signalsets/Cadillac-Lyriq-2025/v03.json');
      final r = run(set, readAll(set, value: 25));
      expect(r.overall, OverallResult.notAssessed);
      expect(r.overallLabel, 'Not assessed');
      expect(r.checks.map((c) => c.id), ids);
      expect(r.checks.map((c) => c.reason),
          everyElement(NotAssessedReason.noSignal));
      expect(r.warnings.single.code, 'NOT_ASSESSED');
      expect(r.warnings.any((w) => w.severity == Severity.ok), isFalse);
      expect(r.toJsonString(), isNot(contains('"ok"')));
    });

    test('Ford hybrid: guessed SOH and temperatures are shown, not graded',
        () {
      final set = bundled('signalsets/Ford-F-150-Hybrid-2021/v01.json');
      // Far beyond every limit: SOH 12 %, a 60 degree temperature spread.
      final r = run(
          set,
          readAll(set, values: {
            'HVBAT_SOH': 12,
            'HVBAT_CELLTEMP_MIN': 5,
            'HVBAT_CELLTEMP_MAX': 65,
          }));
      expect(r.overall, OverallResult.notAssessed);
      expect(
          r.warnings.where((w) => w.severity.index >= Severity.warning.index),
          isEmpty);
      final soh = check(r, 'reported_soh');
      expect(soh.status, CheckStatus.notAssessed);
      expect(soh.reason, NotAssessedReason.unconfirmed);
      expect(soh.statusLabel, 'Not assessed (unconfirmed reading)');
      expect(soh.detail, contains('12.0 %'));
      expect(check(r, 'temperature_spread').reason,
          NotAssessedReason.unconfirmed);
      expect(check(r, 'cell_voltage_spread').reason,
          NotAssessedReason.noSignal);
      expect(check(r, 'module_defects').reason, NotAssessedReason.noSignal);
      // The values are still in the report, marked.
      expect(r.metrics['soh_percent'], 12);
      expect(r.metrics['temp_spread_celsius'], 60);
      expect(r.unconfirmedMetrics,
          containsAll(['soh_percent', 'temp_spread_celsius']));
      expect(r.metricLabel('soh_percent'), 'soh_percent (unconfirmed)');
    });

    test('an unconfirmed cell voltage pair is not graded either', () {
      final r = analyzer.analyze(vehicle: 'v', now: at, readings: {
        'HVBAT_CELL_V_MIN': _r('HVBAT_CELL_V_MIN', 'min', 3.2, 'volts?'),
        'HVBAT_CELL_V_MAX': _r('HVBAT_CELL_V_MAX', 'max', 3.9, 'volts'),
      });
      expect(r.overall, OverallResult.notAssessed);
      expect(check(r, 'cell_voltage_spread').reason,
          NotAssessedReason.unconfirmed);
      expect(r.unconfirmedMetrics, contains('cell_imbalance_volts'));
    });

    test('BMW v03 at rest, all in range: OK, with the four checks listed',
        () {
      final set = bundled('signalsets/BMW-330e-2018/v03.json');
      final r = run(
          set,
          readAll(set, values: {
            'HVBAT_SOH': 83,
            'HVBAT_CELL_V_MIN': 3.900,
            'HVBAT_CELL_V_MAX': 3.908,
            'HVBAT_CELLTEMP_MIN': 22,
            'HVBAT_CELLTEMP_MAX': 25,
          }));
      expect(r.overall, OverallResult.ok);
      expect(r.overallLabel, 'OK');
      expect(r.checks.map((c) => c.id), ids);
      expect(r.checks.map((c) => c.status), everyElement(CheckStatus.passed));
      expect(r.overallSummary, 'No concern in the 4 of 4 checks that ran.');
      expect(r.warnings.single.code, 'OK');
      expect(check(r, 'reported_soh').detail, contains('83.0 %'));
      expect(check(r, 'module_defects').detail, contains('5 modules'));
    });

    test('BMW v03: a confirmed value out of range still warns', () {
      final set = bundled('signalsets/BMW-330e-2018/v03.json');
      final r = run(
          set,
          readAll(set, values: {
            'HVBAT_SOH': 65,
            'HVBAT_CELL_V_MIN': 3.900,
            'HVBAT_CELL_V_MAX': 3.908,
            'HVBAT_CELLTEMP_MIN': 22,
            'HVBAT_CELLTEMP_MAX': 25,
          }));
      expect(r.overall, OverallResult.critical);
      expect(r.overallLabel, 'Critical');
      expect(check(r, 'reported_soh').status, CheckStatus.concern);
      expect(check(r, 'reported_soh').severity, Severity.critical);
      expect(r.warnings.single.code, 'SOH_CRITICAL');
      expect(r.overallSummary, startsWith('1 of the 4 checks that ran'));
    });

    test('in the signal set but silent: not read, and not OK', () {
      // The BMW's SME did not answer: only the J1979 values arrived.
      final set = bundled('signalsets/BMW-330e-2018/v03.json');
      final all = readAll(set);
      final r = run(set, {'HVBAT_SOC_STD': all['HVBAT_SOC_STD']!});
      expect(r.overall, OverallResult.notAssessed);
      expect(r.checks.map((c) => c.reason),
          everyElement(NotAssessedReason.notRead));
    });

    test('one check ran and passed: OK says how many ran', () {
      final r = analyzer.analyze(vehicle: 'v', now: at, readings: {
        'HVBAT_SOH': _r('HVBAT_SOH', 'SOH', 94, 'percent'),
      });
      expect(r.overall, OverallResult.ok);
      expect(r.overallSummary, 'No concern in the 1 of 4 checks that ran.');
    });

    test('as of: the newest reading, in local time; JSON keeps old keys', () {
      // Local wall-clock times, so the text does not depend on the zone the
      // test runs in.
      final newest = DateTime(2026, 12, 8, 14, 5, 30);
      Reading at2(String id, double v, DateTime t) => Reading(
          Signal(
              id: id,
              name: id,
              fmt: const SignalFormat(len: 16, unit: 'percent')),
          v,
          t);
      final r = analyzer.analyze(vehicle: 'v', now: at, readings: {
        'HVBAT_SOH': at2('HVBAT_SOH', 94, newest),
        'HVBAT_SOC': at2(
            'HVBAT_SOC', 60, newest.subtract(const Duration(seconds: 20))),
      });
      expect(r.asOf, newest);
      expect(r.asOfText, startsWith('2026-12-08 14:05 (UTC'));
      expect(r.asOfText, isNot(contains('oldest')));

      // A slow value read minutes earlier is said so.
      final slow = analyzer.analyze(vehicle: 'v', now: at, readings: {
        'HVBAT_SOH': at2('HVBAT_SOH', 94, newest),
        'HVBAT_SOC': at2(
            'HVBAT_SOC', 60, newest.subtract(const Duration(minutes: 7))),
      });
      expect(slow.asOfText,
          contains('the oldest value was read 2026-12-08 13:58'));

      final json = jsonDecode(r.toJsonString()) as Map<String, dynamic>;
      expect(json['asOf'], newest.toUtc().toIso8601String());
      expect(json['overall'], 'ok');
      expect(json['overallSeverity'], 'ok');
      expect((json['checks'] as List).map((c) => (c as Map)['id']), ids);
      expect((json['checks'] as List).first, {
        'id': 'reported_soh',
        'title': 'State of health reported by the vehicle',
        'status': 'passed',
        'detail': 'Read 94.0 %, not below the 80 % limit used here.',
      });
      for (final key in [
        'vehicle',
        'generatedAt',
        'readings',
        'metrics',
        'warnings',
      ]) {
        expect(json.containsKey(key), isTrue, reason: key);
      }

      final none = jsonDecode(analyzer
          .analyze(vehicle: 'v', readings: {}, now: at)
          .toJsonString()) as Map<String, dynamic>;
      expect(none['overall'], 'notAssessed');
      expect(none['overallSeverity'], 'notAssessed');
      expect(((none['checks'] as List).first as Map)['reason'], 'notRead');
    });

    test('equivalent full cycles are labelled as computed', () {
      final r = analyzer.analyze(
          vehicle: 'v',
          now: at,
          ratedAh: 26,
          readings: {
            'HVBAT_AH_DISCHARGED': _r(
                'HVBAT_AH_DISCHARGED', 'out', 33173.13, 'amp_hours?', 'health'),
          });
      expect(r.metricLabel('equivalent_full_cycles'),
          'equivalent_full_cycles (computed by the app, unconfirmed)');
    });
  });

  group('InMemorySampleSink', () {
    test('logs samples and emits wide CSV', () async {
      final sink = InMemorySampleSink();
      await sink.add(LogSample(at, {'HVBAT_SOC': 80.0, 'HVBAT_VOLTAGE': 350.1}));
      await sink.add(LogSample(at.add(const Duration(seconds: 1)), {'HVBAT_SOC': 79.5}));
      final csv = sink.toCsv();
      final lines = csv.split('\n');
      expect(lines.first, 'timestamp,HVBAT_SOC,HVBAT_VOLTAGE');
      // second sample is missing HVBAT_VOLTAGE -> trailing blank cell
      expect(lines[2].endsWith(','), isTrue);
    });
  });
}
