/// The app code carries no vehicle's numbers or signal ids (team review
/// 2026-12-01, bug 6). Drive mode took its battery temperature from two
/// Lyriq-only ids, and with no vehicle loaded a capacity test was graded
/// against the engine's built-in 102 kWh / 352.1 V (the Lyriq's). The pack
/// voltage half of that bug is covered in link_drop_test.dart.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/drive_record.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';

import 'wait_until.dart';

class _Repo implements SignalSetRepository {
  final SignalSet set;
  _Repo(this.set);
  @override
  Future<SignalSet> load(VehicleEntry entry) async => set;
}

final _lyriq = SignalSetRepository.catalogue
    .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');
final _bmw =
    SignalSetRepository.catalogue.firstWhere((v) => v.id == 'BMW-330e-2018');

/// Record a few drive ticks on [source] with [set]; returns the last one
/// and the controller (for its readings). The first full poll is waited for,
/// so the temperatures are there before the first tick.
Future<(DriveTick, AppController)> _drive(
    DataSource source, VehicleEntry vehicle, SignalSet set,
    {required String firstPollHas}) async {
  final c = AppController(repository: _Repo(set));
  addTearDown(c.dispose);
  await c.connectWithSource(source, vehicle);
  await waitUntil(() => c.latest.containsKey(firstPollHas),
      what: 'the first full poll ($firstPollHas)');
  expect(c.startDriveRecording(), isTrue);
  await waitUntil(() => c.driveRecord!.ticks.length > 2,
      what: 'three recorded drive ticks');
  c.finishDriveRecording();
  await c.disconnect();
  return (c.driveRecord!.ticks.last, c);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('battery temperature in a drive record', () {
    final lyriqJson = File(_lyriq.assetPath).readAsStringSync();

    test('BMW: the warmest cell (canonical HVBAT_CELLTEMP_MAX)', () async {
      final set = SignalSet.parse(File(_bmw.assetPath).readAsStringSync());
      final (tick, c) = await _drive(SimulatedBmwSource(), _bmw, set,
          firstPollHas: 'HVBAT_CELLTEMP_MAX');
      expect(tick.tempC, c.latest['HVBAT_CELLTEMP_MAX']!.value);
    });

    test('no cell triple: the warmest battery temperature, whatever its id',
        () async {
      // The Lyriq's two confirmed battery temperatures under other names:
      // the app used to look for HVBAT_TEMP_3 and HVBAT_TEMP_MAIN by name.
      final renamed = lyriqJson
          .replaceAll('"HVBAT_TEMP_3"', '"HVBAT_INLET_T"')
          .replaceAll('"HVBAT_TEMP_4"', '"HVBAT_OUTLET_T"');
      expect(renamed, isNot(lyriqJson));
      final (tick, c) = await _drive(
          SimulatedLyriqSource(), _lyriq, SignalSet.parse(renamed),
          firstPollHas: 'HVBAT_OUTLET_T');
      final inlet = c.latest['HVBAT_INLET_T']!.value;
      final outlet = c.latest['HVBAT_OUTLET_T']!.value;
      expect(tick.tempC, inlet > outlet ? inlet : outlet);
    });

    test('an unconfirmed temperature is left out, not recorded unmarked',
        () async {
      // The same two signals marked unconfirmed, as an imported set's are.
      final set = SignalSet.parse(lyriqJson);
      final unconfirmed =
          lyriqJson.replaceAll('"unit": "celsius"', '"unit": "celsius?"');
      expect(set.signalsById['HVBAT_TEMP_3']!.fmt.unit, 'celsius');
      final (tick, c) = await _drive(
          SimulatedLyriqSource(), _lyriq, SignalSet.parse(unconfirmed),
          firstPollHas: 'HVBAT_TEMP_3');
      expect(c.latest['HVBAT_TEMP_3']!.unit, 'celsius?');
      expect(tick.tempC, isNull);
      expect(tick.kw, isNot(0)); // the tick itself is recorded
    });
  });

  test('no capacity test without a vehicle to grade it against', () {
    final c = AppController();
    addTearDown(c.dispose);
    expect(c.capacityConfig, isNull);
    expect(c.capacityTestAvailable, isFalse);
    c.startCapacityTest();
    expect(c.capacityTest, isNull);
  });
}
