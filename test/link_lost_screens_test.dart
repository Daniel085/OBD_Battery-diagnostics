/// What the dashboard, drive and capacity screens show when the adapter's
/// link is lost (team review 2026-12-01, bug 5): the loss is said on the
/// screen itself, nothing keeps spinning, old values are not called live,
/// and Reconnect brings the screen back to what it was doing.
///
/// Everything here runs on the test binding's fake clock: the simulator
/// answers without waiting, and `tester.pump(duration)` moves the poll timer
/// and the drive loop along.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';
import 'package:obd_battery_diagnostics/ui/capacity_screen.dart';
import 'package:obd_battery_diagnostics/ui/dashboard_screen.dart';
import 'package:obd_battery_diagnostics/ui/drive_screen.dart';

class _Repo implements SignalSetRepository {
  @override
  Future<SignalSet> load(VehicleEntry entry) async =>
      SignalSet.parse(File(entry.assetPath).readAsStringSync());
}

/// A source whose link can be dropped, failing every send afterwards the way
/// `ElmBleSource` does. Connecting again restores it.
class _DroppableSource implements DataSource {
  final DataSource inner;

  /// Drop the link when the first request to the vehicle arrives (the
  /// adapter set-up before it still answers).
  bool dropOnFirstRequest;
  bool _dropped = false;
  _DroppableSource(this.inner, {this.dropOnFirstRequest = false});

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
    if (dropOnFirstRequest && !command.toUpperCase().startsWith('AT')) {
      dropOnFirstRequest = false;
      _dropped = true;
    }
    if (_dropped) throw StateError('ElmBleSource not connected');
    return inner.send(command, timeout: timeout);
  }
}

final _lyriq = SignalSetRepository.catalogue
    .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');
final _bmw =
    SignalSetRepository.catalogue.firstWhere((v) => v.id == 'BMW-330e-2018');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppController controller;
  setUp(() => controller = AppController(repository: _Repo())
    ..pollInterval = const Duration(milliseconds: 50));

  Future<void> show(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: controller,
      child: MaterialApp(home: screen),
    ));
    await tester.pump();
  }

  /// Take the screen down and let the loops and timers run out.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await controller.disconnect();
    await tester.pump(const Duration(seconds: 1));
    controller.dispose();
  }

  testWidgets('dashboard: a drop before the first reply stops the spinner',
      (tester) async {
    final source =
        _DroppableSource(SimulatedLyriqSource(), dropOnFirstRequest: true);
    await controller.connectWithSource(source, _lyriq);
    await show(tester, const DashboardScreen());

    expect(controller.phase, ConnectionPhase.error);
    expect(controller.latest, isEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Waiting for first readings'), findsNothing);
    expect(find.textContaining('Lost the connection'), findsOneWidget);
    expect(find.text('Nothing was read on this connection.'), findsOneWidget);
    expect(find.textContaining('No readings were received'), findsOneWidget);

    // Reconnect from where the user is: readings arrive, the banner goes.
    await tester.tap(find.text('Reconnect'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.phase, ConnectionPhase.polling);
    expect(find.textContaining('Lost the connection'), findsNothing);
    expect(find.textContaining('No readings were received'), findsNothing);
    expect(controller.latest, isNotEmpty);
    await close(tester);
  });

  for (final vehicle in [_lyriq, _bmw]) {
    testWidgets(
        'drive (${vehicle.id}): a drop is said on the screen, and Reconnect '
        'goes back to the power feed', (tester) async {
      final source = _DroppableSource(
          vehicle == _bmw ? SimulatedBmwSource() : SimulatedLyriqSource());
      await controller.connectWithSource(source, vehicle);
      await show(tester, const DriveScreen());
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller.driveModeActive, isTrue);
      expect(find.text('kW'), findsOneWidget);
      expect(find.textContaining('Lost the connection'), findsNothing);

      source.drop();
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.phase, ConnectionPhase.error);
      expect(find.textContaining('Lost the connection'), findsOneWidget);
      expect(find.textContaining('Values below are not live'), findsOneWidget);

      await tester.tap(find.text('Reconnect'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.phase, ConnectionPhase.polling);
      expect(find.textContaining('Lost the connection'), findsNothing);
      // Still the drive screen, so drive mode again: fresh samples, the
      // power figure back, and no spinner left waiting for them.
      expect(controller.driveModeActive, isTrue);
      expect(controller.driveSession?.sampleCount ?? 0, greaterThan(2));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('kW'), findsOneWidget);
      await close(tester);
    });
  }

  testWidgets('drive: a drop before the first sample stops the spinner',
      (tester) async {
    final source = _DroppableSource(SimulatedLyriqSource());
    await controller.connectWithSource(source, _lyriq);
    await tester.pump(const Duration(milliseconds: 100));
    source.drop();
    await show(tester, const DriveScreen());
    await tester.pump(const Duration(milliseconds: 100));

    expect(controller.phase, ConnectionPhase.error);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Lost the connection'), findsOneWidget);
    expect(
        find.textContaining('No power samples were received'), findsOneWidget);
    await close(tester);
  });

  testWidgets('capacity: after a drop the last current is not called live',
      (tester) async {
    final source = _DroppableSource(SimulatedLyriqSource());
    await controller.connectWithSource(source, _lyriq);
    await tester.pump(const Duration(milliseconds: 100));
    controller.startCapacityTest();
    await tester.pump(const Duration(milliseconds: 100));
    await show(tester, const CapacityScreen());
    // The simulator charges at a steady -22.75 A.
    expect(find.textContaining('Charging'), findsOneWidget);
    expect(find.textContaining(RegExp(r'live: -2\d\.\d A')), findsOneWidget);

    source.drop();
    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.phase, ConnectionPhase.error);
    expect(find.textContaining('Lost the connection'), findsOneWidget);
    expect(find.textContaining(RegExp(r'live: -?\d')), findsNothing);
    expect(
        find.textContaining(RegExp(r'last read: -2\d\.\d A')), findsOneWidget);
    // The charge may well be going on; the app just cannot see it.
    expect(find.textContaining('Charging'), findsNothing);
    expect(find.textContaining('Not connected'), findsOneWidget);

    await tester.tap(find.text('Reconnect'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Lost the connection'), findsNothing);
    expect(find.textContaining(RegExp(r'live: -2\d\.\d A')), findsOneWidget);
    await close(tester);
  });
}
