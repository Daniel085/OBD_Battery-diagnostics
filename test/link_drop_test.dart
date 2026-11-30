/// The adapter's BLE link dropping mid-session, and the pack voltage used for
/// power figures. Both came out of the 2026-11-27..29 Lyriq captures: the app
/// kept polling a dead link (hundreds of "not connected" lines a minute in
/// the recording), and the drive kW used Lyriq DID 2429, which turned out to
/// move with current while driving (signal set v03).
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';

class _InMemoryRepo implements SignalSetRepository {
  final SignalSet set;
  _InMemoryRepo(this.set);
  @override
  Future<SignalSet> load(VehicleEntry entry) async => set;
}

/// A source whose link can be dropped, failing every send afterwards the way
/// `ElmBleSource` does.
class _DroppableSource implements DataSource {
  final DataSource inner;
  bool _dropped = false;
  int sends = 0;
  _DroppableSource(this.inner);

  void drop() => _dropped = true;

  @override
  String get name => inner.name;
  @override
  bool get isConnected => !_dropped && inner.isConnected;
  @override
  Future<void> connect() => inner.connect();
  @override
  Future<void> disconnect() => inner.disconnect();
  @override
  Future<String> send(String command, {Duration? timeout}) async {
    sends++;
    if (_dropped) throw StateError('ElmBleSource not connected');
    return inner.send(command, timeout: timeout);
  }
}

SignalSet _load(String path) =>
    SignalSet.parse(File(path).readAsStringSync());

final _lyriq = SignalSetRepository.catalogue
    .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');
final _bmw =
    SignalSetRepository.catalogue.firstWhere((v) => v.id == 'BMW-330e-2018');

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 150 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('a dropped link stops polling', () {
    test('normal poll: error shown, no more sends', () async {
      final controller = AppController(
          repository: _InMemoryRepo(_load(_lyriq.assetPath)))
        ..pollInterval = const Duration(milliseconds: 50);
      final source = _DroppableSource(SimulatedLyriqSource());
      await controller.connectWithSource(source, _lyriq);
      await _until(() => controller.latest.containsKey('HVBAT_CURRENT'));
      expect(controller.phase, ConnectionPhase.polling);

      source.drop();
      await _until(() => controller.phase == ConnectionPhase.error);
      expect(controller.phase, ConnectionPhase.error);
      expect(controller.errorMessage, contains('Lost the connection'));

      final after = source.sends;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(source.sends, after, reason: 'polling must stop');
      controller.dispose();
    });

    test('drive mode: leaves drive mode, error shown, no more sends',
        () async {
      final controller = AppController(
          repository: _InMemoryRepo(_load(_lyriq.assetPath)));
      final source = _DroppableSource(SimulatedLyriqSource());
      await controller.connectWithSource(source, _lyriq);
      expect(controller.startDriveMode(), isTrue);
      await _until(() => (controller.driveSession?.sampleCount ?? 0) > 2);

      source.drop();
      await _until(() => !controller.driveModeActive);
      expect(controller.driveModeActive, isFalse);
      expect(controller.phase, ConnectionPhase.error);

      final after = source.sends;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(source.sends, after, reason: 'the drive loop must stop');
      controller.dispose();
    });
  });

  group('pack voltage for power figures', () {
    test('Lyriq: the nominal 352.1 V from the signal set, not DID 2429',
        () async {
      final controller = AppController(
          repository: _InMemoryRepo(_load(_lyriq.assetPath)));
      await controller.connectWithSource(SimulatedLyriqSource(), _lyriq);
      await _until(() => controller.latest.containsKey('PT_VALUE_2429'));
      // 2429 is still read (it reads 352.09 in the simulator) but no longer
      // used as a voltage.
      final v = controller.packVolts!;
      expect(v.volts, 352.1);
      expect(v.nominal, isTrue);
      await controller.disconnect();
      controller.dispose();
    });

    test('BMW: the live pack voltage', () async {
      final controller = AppController(
          repository: _InMemoryRepo(_load(_bmw.assetPath)));
      await controller.connectWithSource(SimulatedBmwSource(), _bmw);
      await _until(() => controller.latest.containsKey('HVBAT_VOLTAGE'));
      final v = controller.packVolts!;
      expect(v.volts, controller.latest['HVBAT_VOLTAGE']!.value);
      expect(v.nominal, isFalse);
      await controller.disconnect();
      controller.dispose();
    });
  });
}
