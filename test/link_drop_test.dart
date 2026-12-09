/// The adapter's BLE link dropping mid-session, and the pack voltage used for
/// power figures. Both came out of the 2026-11-27..29 Lyriq captures: the app
/// kept polling a dead link (hundreds of "not connected" lines a minute in
/// the recording), and the drive kW used Lyriq DID 2429, which turned out to
/// move with current while driving (signal set v03).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';
import 'package:obd_battery_diagnostics/ui/dashboard_screen.dart';

import 'wait_until.dart';

class _InMemoryRepo implements SignalSetRepository {
  final SignalSet set;
  _InMemoryRepo(this.set);
  @override
  Future<SignalSet> load(VehicleEntry entry) async => set;
}

/// A source whose link can be dropped, failing every send afterwards the way
/// `ElmBleSource` does. Connecting again restores it.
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
  Future<void> connect() {
    _dropped = false;
    return inner.connect();
  }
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

/// Fails the test when [done] does not come true (it used to return
/// quietly after 3 s, leaving the next `expect` to explain, or not).
Future<void> _until(bool Function() done) => waitUntil(done);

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

    test('drive mode: reconnecting goes back into it, unless the user left',
        () async {
      final controller = AppController(
          repository: _InMemoryRepo(_load(_lyriq.assetPath)));
      final source = _DroppableSource(SimulatedLyriqSource());
      await controller.connectWithSource(source, _lyriq);
      expect(controller.startDriveMode(), isTrue);
      await _until(() => (controller.driveSession?.sampleCount ?? 0) > 2);
      source.drop();
      await _until(() => controller.phase == ConnectionPhase.error);
      expect(controller.driveModeActive, isFalse);

      // Still on the drive screen: Reconnect resumes the power feed (the
      // screen used to wait for samples the normal poll never sends).
      await controller.reconnect();
      expect(controller.phase, ConnectionPhase.polling);
      expect(controller.driveModeActive, isTrue);
      await _until(() => (controller.driveSession?.sampleCount ?? 0) > 2);

      // Dropped again, but this time the user leaves the drive screen
      // (which stops drive mode) before reconnecting: normal polling.
      source.drop();
      await _until(() => controller.phase == ConnectionPhase.error);
      controller.stopDriveMode();
      await controller.reconnect();
      expect(controller.phase, ConnectionPhase.polling);
      expect(controller.driveModeActive, isFalse);
      await _until(() => controller.latest.containsKey('HVBAT_TEMP_3'));
      expect(controller.driveSession, isNull);

      await controller.disconnect();
      controller.dispose();
    });
  });

  group('pack voltage for power figures', () {
    test('Lyriq: the nominal 352.1 V from the signal set, not DID 2429',
        () async {
      final controller = AppController(
          repository: _InMemoryRepo(_load(_lyriq.assetPath)));
      await controller.connectWithSource(SimulatedLyriqSource(), _lyriq);
      await _until(() => controller.latest.containsKey('HVBAT_2429'));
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

  testWidgets('dashboard: a dropped link shows a banner; Reconnect resumes',
      (tester) async {
    final controller = AppController(
        repository: _InMemoryRepo(_load(_lyriq.assetPath)))
      ..pollInterval = const Duration(milliseconds: 50);
    final source = _DroppableSource(SimulatedLyriqSource());
    await tester.runAsync(() async {
      await controller.connectWithSource(source, _lyriq);
      await _until(() => controller.latest.containsKey('HVBAT_CURRENT'));
    });
    await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: const MaterialApp(home: DashboardScreen()),
    ));
    await tester.pump();
    expect(find.textContaining('Lost the connection'), findsNothing);

    await tester.runAsync(() async {
      source.drop();
      await _until(() => controller.phase == ConnectionPhase.error);
    });
    await tester.pump();
    // Said on the dashboard itself, with the age of what is still shown.
    expect(find.textContaining('Lost the connection'), findsOneWidget);
    expect(find.textContaining('Values below are not live'), findsOneWidget);
    expect(controller.canReconnect, isTrue);

    await tester.tap(find.text('Reconnect'));
    await tester.runAsync(() async {
      await _until(() =>
          controller.phase == ConnectionPhase.polling &&
          controller.latest.containsKey('HVBAT_CURRENT'));
    });
    await tester.pump();
    expect(controller.phase, ConnectionPhase.polling);
    expect(find.textContaining('Lost the connection'), findsNothing);

    await tester.runAsync(controller.disconnect);
    expect(controller.canReconnect, isFalse, reason: 'a chosen disconnect');
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  test('drive mode: no power figure without a known pack voltage', () async {
    // The Lyriq set without its nominal voltage: before, drive mode fell
    // back to a hard-coded 352.1 V (the Lyriq's) for any vehicle.
    final json = jsonDecode(File(_lyriq.assetPath).readAsStringSync())
        as Map<String, dynamic>;
    (json['pack'] as Map<String, dynamic>).remove('nominalVoltage');
    final controller = AppController(
        repository: _InMemoryRepo(SignalSet.parse(jsonEncode(json))));
    await controller.connectWithSource(SimulatedLyriqSource(), _lyriq);
    expect(controller.startDriveMode(), isTrue);
    await _until(() => controller.latest.containsKey('HVBAT_CURRENT'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(controller.packVolts, isNull);
    expect(controller.driveSession?.sampleCount ?? 0, 0);
    controller.stopDriveMode();
    await controller.disconnect();
    controller.dispose();
  });
}
