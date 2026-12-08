import 'dart:io';

import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';
import 'package:test/test.dart';

void main() {
  test('simulated BMW source answers the whole v03 set (12 V additions)',
      () async {
    final set = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v03.json').readAsStringSync());
    final source = SimulatedBmwSource();
    await source.connect();
    final client = DiagnosticsClient(source, set);
    await client.initialize();

    final failures = <CommandFailure>[];
    final all = await client.readAll(onFailure: failures.add);

    expect(failures, isEmpty, reason: failures.join('\n'));
    expect(all['LVBAT_REGISTERED_KM']!.value, 77690);
    expect(all['LVBAT_TOPUP2_KM']!.value, 76893);
    expect(all['LVBAT_VOLTAGE']!.value, closeTo(14.58, 0.01));
    expect(all['AUXBAT_CHARGER_VOLTAGE']!.value, closeTo(14.30, 0.001));
  });

  test('simulated BMW source drives a full decode via DiagnosticsClient',
      () async {
    final set = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v02.json').readAsStringSync());
    final source = SimulatedBmwSource();
    await source.connect();
    final client = DiagnosticsClient(source, set);
    await client.initialize();

    final failures = <CommandFailure>[];
    final all = await client.readAll(onFailure: failures.add);

    // Every BMW signal should decode with a plausible value.
    expect(failures, isEmpty, reason: failures.join('\n'));
    expect(all['HVBAT_SOC']!.value, inInclusiveRange(0, 100));
    expect(all['HVBAT_SOH']!.value, inInclusiveRange(50, 100));
    expect(all['HVBAT_SOC_WINDOW_MAX']!.value, closeTo(78.0, 1e-9));
    expect(all['HVBAT_VOLTAGE']!.value, inInclusiveRange(300, 330));
    expect(all['HVBAT_CELL_SOC_AVG']!.value, inInclusiveRange(60, 90));
    expect(all['HVBAT_CELL_V_MIN']!.value, inInclusiveRange(3.0, 4.3));
    expect(all['HVBAT_CELL_V_MAX']!.value,
        greaterThanOrEqualTo(all['HVBAT_CELL_V_MIN']!.value));
    expect(all['HVBAT_CELLTEMP_MAX']!.value,
        greaterThanOrEqualTo(all['HVBAT_CELLTEMP_MIN']!.value));
  });

  test('simulated BMW SME ignores the old malformed framing', () async {
    // Regression for the Aug 2026 on-vehicle miss: "0722DDBC" without ATCEA
    // goes out as 04 07 22 DD BC. A real SME (and this simulator) ignores it.
    final source = SimulatedBmwSource();
    await source.connect();
    await source.send('ATSH6F1');
    expect(await source.send('0722DDBC'), contains('NO DATA'));
    expect(await source.send('22DDBC'), contains('NO DATA'));
    await source.send('ATCEA07');
    expect(await source.send('22DDBC'), contains('607 F1'));
  });

  test('simulated BMW multi-frame needs flow control 07 30 00 00', () async {
    final source = SimulatedBmwSource();
    await source.connect();
    await source.send('ATCEA07');
    // Adapter's default FC (no address byte): only the First Frame arrives,
    // exactly as with the Viecar on the car.
    expect(await source.send('22DFA0'), isNot(contains('607 F1 21')));
    await source.send('ATFCSD07300000');
    await source.send('ATFCSM1');
    expect(await source.send('22DFA0'), contains('607 F1 2A'));
  });

  test('simulated Lyriq source answers the ENTIRE Lyriq signal set', () async {
    final set = SignalSet.parse(
        File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync());
    final source = SimulatedLyriqSource();
    await source.connect();
    final client = DiagnosticsClient(source, set);
    await client.initialize();

    final failures = <CommandFailure>[];
    final all = await client.readAll(onFailure: failures.add);

    // No signal may fail — the demo must exercise every confirmed signal.
    expect(failures, isEmpty, reason: failures.join('\n'));
    expect(all.length, set.signalsById.length,
        reason: 'every signal in the set decodes');

    // The charge simulation: steady ~-22.75 A so the capacity test demos.
    expect(all['HVBAT_CURRENT']!.value, inInclusiveRange(-23.1, -22.4));
    expect(all['HVBAT_2429']!.value, closeTo(352.09, 0.01));
    expect(all['HVBAT_MODULE_V_1']!.value, inInclusiveRange(50.5, 51.5));
    expect(all['HVBAT_THERMAL_SETPOINT']!.value,
        closeTo(32.75, 0.001)); // constant on the car
    expect(all['EVSE_PILOT_CURRENT']!.value, closeTo(38.8, 0.001));
    expect(all['ODOMETER']!.value, closeTo(31737.28, 0.1));
    expect(all['LV_RAIL_VOLTAGE']!.value, inInclusiveRange(13.1, 13.4));
    expect(all['VEHICLE_SPEED']!.value, 0); // parked while charging
    expect(all['WHEEL_SPEED_FL']!.value, 0);
  });
}
