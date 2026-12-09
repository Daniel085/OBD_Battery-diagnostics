import 'dart:io';

import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/display_units.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/protocol/uds.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:test/test.dart';

/// Verifies the Lyriq battery signals confirmed on-vehicle 2026-08-14/15
/// decode the exact captured responses to the values observed on the car.
void main() {
  late SignalSet set;
  setUpAll(() => set = SignalSet.parse(
      File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync()));

  double decodeFromResponse(String id, List<int> message) {
    final cmd = set.commands.firstWhere((c) => c.signals.any((s) => s.id == id));
    final resp = parseResponse(message,
        requestService: 0x22, identifierLength: 2);
    return cmd.signals.firstWhere((s) => s.id == id).fmt.decode(resp.data);
  }

  test('pack current decodes charging capture FE39 -> -22.75 A', () {
    // ECU 17, captured at 9.22 kW AC charge
    final v = decodeFromResponse('HVBAT_CURRENT', [0x62, 0x24, 0x14, 0xFE, 0x39]);
    expect(v, closeTo(-22.75, 0.001));
  });

  test('pack current decodes Ready aux-draw capture 0012 -> +0.9 A', () {
    final v = decodeFromResponse('HVBAT_CURRENT', [0x62, 0x24, 0x14, 0x00, 0x12]);
    expect(v, closeTo(0.9, 0.001));
  });

  test('2429 decodes 5806 -> 352.09 V, but is no longer the pack voltage', () {
    final v = decodeFromResponse('HVBAT_2429', [0x62, 0x24, 0x29, 0x58, 0x06]);
    expect(v, closeTo(352.09, 0.01));
    // v03: it moves against the current while driving, so the app must not
    // use it for power or show it as the pack voltage.
    expect(set.signalsById.containsKey('HVBAT_NOMINAL_VOLTAGE'), isFalse);
    expect(set.signalsById['HVBAT_2429']!.fmt.unit, 'volts?');
  });

  test('odometer decodes 001EFE52 -> 31737.3 km (= dash 19,720 mi)', () {
    final v = decodeFromResponse(
        'ODOMETER', [0x62, 0x44, 0x8F, 0x00, 0x1E, 0xFE, 0x52]);
    expect(v, closeTo(31737.28, 0.1));
    expect(v / 1.609344, closeTo(19720, 1)); // matches the dash in miles
  });

  test('EVSE pilot decodes 0184 -> 38.8 A (9.3 kW EVSE) and 0064 -> 10.0 A', () {
    expect(decodeFromResponse('EVSE_PILOT_CURRENT', [0x62, 0x41, 0x49, 0x01, 0x84]),
        closeTo(38.8, 0.001));
    expect(decodeFromResponse('EVSE_PILOT_CURRENT', [0x62, 0x41, 0x49, 0x00, 0x64]),
        closeTo(10.0, 0.001));
  });

  test('12V rail decodes 0x85 -> 13.3 V (33E5 correction)', () {
    final v = decodeFromResponse('LV_RAIL_VOLTAGE', [0x62, 0x33, 0xE5, 0x85]);
    expect(v, closeTo(13.3, 0.001));
  });

  test('battery signals present, grouped, and addressed to the right ECUs', () {
    final current = set.commands
        .firstWhere((c) => c.signals.any((s) => s.id == 'HVBAT_CURRENT'));
    expect(current.hdr, '18DA17F1');
    expect(current.rax, '18DAF117');
    final odo = set.commands
        .firstWhere((c) => c.signals.any((s) => s.id == 'ODOMETER'));
    expect(odo.hdr, '18DA40F1');
    expect(set.signalsById['HVBAT_CURRENT']!.group, 'summary');
    expect(set.signalsById['EVSE_PILOT_CURRENT']!.group, 'charging');
    // The wrong pack-voltage signal must be gone.
    expect(set.signalsById.containsKey('HVBAT_PACK_VOLTAGE'), isFalse);
  });

  // v02 corrections from the 2026-09-27 charge (docs/lyriq-re-log.md).
  test('434F is a raw byte; raw 0 is "no value" and is dropped',
      () async {
    final cmd = set.commands
        .firstWhere((c) => c.signals.any((s) => s.id == 'HVBAT_TEMP_434F'));
    Future<List<double>> readWith(String byte) async {
      final source = ReplaySource({'22434F': '18DAF140 04 62 43 4F $byte\r>'});
      await source.connect();
      final client = DiagnosticsClient(source, set);
      await client.initialize();
      return [for (final r in await client.read(cmd)) r.value];
    }

    expect(await readWith('00'), isEmpty);
    expect(await readWith('46'), [70.0]); // raw, no longer byte - 40
    expect(await readWith('64'), [100.0]);
  });

  test('not-live 4127 and 4124 follow the display unit, still marked', () {
    const us = DisplayUnits(
        temperature: TemperatureUnit.fahrenheit, distance: DistanceUnit.miles);
    for (final id in [
      'HVBAT_THERMAL_SETPOINT',
      'HVBAT_TEMP_4124_LATCHED',
      'HVBAT_44C0_1'
    ]) {
      final unit = set.signalsById[id]!.fmt.unit!;
      expect(unit, 'celsius?', reason: id);
      // Converted like any temperature (32.75 °C = 90.95 °F), with the `?`
      // kept: the unit is still unidentified.
      expect(us.convert(unit, 32.75), closeTo(90.95, 1e-9), reason: id);
      expect(us.symbolFor(unit), '°F?', reason: id);
    }
    // A live, identified temperature does follow the setting.
    final live = set.signalsById['HVBAT_TEMP_3']!.fmt.unit!;
    expect(us.convert(live, 25), 77);
    expect(us.symbolFor(live), '°F');
  });

  test('4124, 434F and 416C-E are out of their groups; 4149 unverified', () {
    expect(set.signalsById.containsKey('HVBAT_TEMP_2'), isFalse);
    final latched = set.signalsById['HVBAT_TEMP_4124_LATCHED']!;
    expect(latched.group, 'other');
    final temps = set.commands
        .expand((c) => c.signals)
        .where((s) => s.group == 'temperature')
        .map((s) => s.id);
    expect(temps, isNot(contains('HVBAT_TEMP_4124_LATCHED')));
    expect(temps, isNot(contains('HVBAT_TEMP_434F')));
    expect(set.signalsById.containsKey('HVBAT_TEMP_MAIN'), isFalse);
    for (final i in [1, 2, 3]) {
      final s = set.signalsById['HVBAT_MODULE_V_$i']!;
      expect(s.name, contains('not live'));
      expect(s.group, 'other');
    }
    expect(set.signalsById['EVSE_PILOT_CURRENT']!.name, contains('not the pilot'));
    expect(set.signalsById['EVSE_PILOT_CURRENT']!.fmt.unit, 'amps?');
    // 451D is not SOH (41 with capacity at 94 %): out of the SoH history.
    expect(set.signalsById.containsKey('HVBAT_BMS_HEALTH_INDEX'), isFalse);
    expect(set.signalsById['HVBAT_451D']!.group, 'other');
    expect(set.signalsById['HVBAT_TEMP_434F']!.fmt.unit, 'code');
    expect(set.signalsById['STEERING_ANGLE']!.fmt.unit, 'degrees?');
  });
}
