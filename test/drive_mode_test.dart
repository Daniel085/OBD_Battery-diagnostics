import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';

import 'wait_until.dart';

class _InMemoryRepo implements SignalSetRepository {
  final SignalSet set;
  _InMemoryRepo(this.set);
  @override
  Future<SignalSet> load(VehicleEntry entry) async => set;
}

/// A BMW whose motor ECU (3A) never answers.
class _NoMotorEcu implements DataSource {
  final DataSource inner;
  String _cea = '';
  int motorRequests = 0;
  _NoMotorEcu(this.inner);

  @override
  String get name => inner.name;
  @override
  bool get isConnected => inner.isConnected;
  @override
  Future<void> connect() => inner.connect();
  @override
  Future<void> disconnect() => inner.disconnect();
  @override
  Future<String> send(String command, {Duration? timeout}) async {
    if (command.startsWith('ATCEA')) _cea = command.substring(5);
    if (!command.startsWith('AT') && _cea == '3A') {
      motorRequests++;
      return 'NO DATA\r>';
    }
    return inner.send(command, timeout: timeout);
  }
}

/// Counts how often [request] is sent, and can keep one of them in flight:
/// after [hold], the reply to the next [request] waits for [release].
class _CountingSource implements DataSource {
  final DataSource inner;
  final String request;
  int requests = 0;
  bool inFlight = false;
  Completer<void>? _gate;
  _CountingSource(this.inner, this.request);

  void hold() => _gate = Completer<void>();
  void release() {
    _gate?.complete();
    _gate = null;
  }

  @override
  String get name => inner.name;
  @override
  bool get isConnected => inner.isConnected;
  @override
  Future<void> connect() => inner.connect();
  @override
  Future<void> disconnect() => inner.disconnect();
  @override
  Future<String> send(String command, {Duration? timeout}) async {
    if (command == request) {
      requests++;
      final gate = _gate;
      if (gate != null) {
        inFlight = true;
        await gate.future;
        inFlight = false;
      }
    }
    return inner.send(command, timeout: timeout);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('drive mode fast-polls pack current and accumulates a session',
      () async {
    final set = SignalSet.parse(
        File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync());
    final controller = AppController(repository: _InMemoryRepo(set))
      ..pollInterval = const Duration(milliseconds: 50);
    final lyriq = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');

    await controller.connectWithSource(SimulatedLyriqSource(), lyriq);
    await waitUntil(() => controller.latest.containsKey('HVBAT_TEMP_3'),
        what: 'the first full poll');
    expect(controller.startDriveMode(), isTrue);
    expect(controller.driveModeActive, isTrue);

    final session = controller.driveSession!;
    await waitUntil(() => session.sampleCount > 5,
        what: 'six drive-mode power samples');

    // Sim charges at ~-22.75 A × 352.09 V ≈ -8.0 kW: all regen, no draw.
    expect(session.currentKw, closeTo(-8.0, 0.5));
    expect(session.peakRegenKw, closeTo(8.0, 0.5));
    expect(session.peakDrawKw, 0);
    expect(session.energyRecoveredKwh, greaterThan(0));
    expect(session.energyUsedKwh, 0);

    // Drive mode reads only the pack current: a value the full poll reads,
    // once taken away, stays away while drive mode runs...
    controller.latest.remove('HVBAT_TEMP_3');
    final before = session.sampleCount;
    await waitUntil(() => session.sampleCount >= before + 3,
        what: 'three more drive-mode samples');
    expect(controller.latest.containsKey('HVBAT_TEMP_3'), isFalse,
        reason: 'the full poll must not run during drive mode');

    // ...and comes back once stopping has resumed the all-signals poll.
    controller.stopDriveMode();
    expect(controller.driveModeActive, isFalse);
    await waitUntil(() => controller.latest.containsKey('HVBAT_TEMP_3'),
        what: 'normal polling to resume after drive mode');

    await controller.disconnect();
    controller.dispose();
  });

  test('BMW drive mode: a running, stationary car is drawing, never regen',
      () async {
    // The SME's raw current sign is +charge; the signal set negates it to the
    // app's +discharge convention. The sim replays the real parked-running
    // read (raw -1.48 A): that is a small draw, and must not show as regen.
    final set = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v02.json').readAsStringSync());
    final controller = AppController(repository: _InMemoryRepo(set));
    final bmw = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'BMW-330e-2018');

    await controller.connectWithSource(SimulatedBmwSource(), bmw);
    expect(controller.startDriveMode(), isTrue);
    final session = controller.driveSession!;
    await waitUntil(() => session.sampleCount > 5,
        what: 'six drive-mode power samples');

    // ~1.1-1.9 A x ~316 V: a few hundred watts out of the pack.
    expect(session.currentKw, inInclusiveRange(0.3, 0.65));
    expect(session.peakRegenKw, 0);
    expect(session.peakDrawKw, greaterThan(0));
    expect(session.energyRecoveredKwh, 0);
    expect(session.energyUsedKwh, greaterThan(0));

    await controller.disconnect();
    controller.dispose();
  });

  test('BMW drive mode also reads the motor signals, at a lower rate',
      () async {
    final set = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v02.json').readAsStringSync());
    final controller = AppController(repository: _InMemoryRepo(set))
      ..driveExtrasSpacing = const Duration(milliseconds: 100);
    final bmw = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'BMW-330e-2018');

    await controller.connectWithSource(SimulatedBmwSource(), bmw);
    expect(controller.hasDriveExtras, isTrue);
    // Start from a clean slate so the values below come from drive mode.
    controller.latest.removeWhere((id, _) => id.startsWith('MOTOR_'));
    expect(controller.startDriveMode(), isTrue);
    await waitUntil(
        () =>
            controller.driveExtraReadings.length == 5 &&
            controller.driveSession!.sampleCount > 4,
        what: 'the motor readings and five power samples');

    final motor = {
      for (final r in controller.driveExtraReadings) r.signal.id: r.value
    };
    expect(motor.keys, [
      'MOTOR_TEMP_1',
      'MOTOR_TEMP_2',
      'MOTOR_RPM',
      'MOTOR_TORQUE',
      'MOTOR_TORQUE_TARGET',
    ]);
    expect(motor['MOTOR_TEMP_1'], closeTo(39.7, 0.2));
    expect(motor['MOTOR_TEMP_2'], closeTo(41.7, 0.2));
    expect(motor['MOTOR_RPM'], 0);
    expect(controller.driveExtrasResponding, isTrue);

    // The power feed keeps running between motor reads, and switching ECUs
    // back and forth does not corrupt it.
    final session = controller.driveSession!;
    expect(session.sampleCount, greaterThan(4));
    expect(session.currentKw, inInclusiveRange(0.3, 0.65));
    expect(session.peakRegenKw, 0);

    await controller.disconnect();
    controller.dispose();
  });

  test('motor reads that never answer are dropped; power keeps flowing',
      () async {
    final set = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v02.json').readAsStringSync());
    final controller = AppController(repository: _InMemoryRepo(set))
      ..driveExtrasSpacing = const Duration(milliseconds: 50);
    final bmw = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'BMW-330e-2018');
    final source = _NoMotorEcu(SimulatedBmwSource());

    await controller.connectWithSource(source, bmw);
    // Let the first full poll finish (the simulator answers without waiting,
    // so it is done once the event queue has run); count only drive mode's
    // requests.
    await pumpEventQueue();
    expect(controller.latest.containsKey('HVBAT_SOC'), isTrue);
    source.motorRequests = 0;
    expect(controller.startDriveMode(), isTrue);
    final session = controller.driveSession!;
    await waitUntil(() => !controller.driveExtrasResponding,
        what: 'the motor commands to be dropped');

    expect(controller.driveExtraReadings, isEmpty);
    // Two commands, three tries each...
    expect(source.motorRequests, 6);
    // ...then no more motor requests, while the power feed carries on well
    // past the next turns the motor reads would have had.
    final dropped = session.sampleCount;
    await waitUntil(() => session.sampleCount >= dropped + 5,
        what: 'five power samples after the motor commands were dropped');
    expect(source.motorRequests, 6);
    expect(controller.driveModeActive, isTrue);

    await controller.disconnect();
    controller.dispose();
  });

  // Runs on the test binding's fake clock (`tester.pump` moves it): the
  // simulator answers at once and the loop's 50 ms floor is a timer, so the
  // counts below are requests per simulated second and do not depend on how
  // fast the machine is.
  testWidgets('leaving and re-entering drive mode mid-read leaves one loop',
      (tester) async {
    final set = SignalSet.parse(
        File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync());
    // No normal poll falls inside the test after the one at connect.
    final controller = AppController(repository: _InMemoryRepo(set))
      ..pollInterval = const Duration(hours: 1);
    final lyriq = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');
    // The Lyriq's pack-current request (ECU 17, DID 2414).
    final source = _CountingSource(SimulatedLyriqSource(), '222414');
    await controller.connectWithSource(source, lyriq);
    await tester.pump();
    expect(source.requests, 1, reason: 'the full poll at connect');

    Future<int> requestsInOneSecond() async {
      final before = source.requests;
      await tester.pump(const Duration(seconds: 1));
      return source.requests - before;
    }

    expect(controller.startDriveMode(), isTrue);
    final single = await requestsInOneSecond();
    // One loop with a 50 ms floor per cycle.
    expect(single, inInclusiveRange(19, 21));

    // The QA probe: three times out of drive mode and back in, each time
    // with a pack-current read still waiting for its reply.
    for (var i = 0; i < 3; i++) {
      source.hold();
      await tester.pump(const Duration(milliseconds: 100));
      expect(source.inFlight, isTrue, reason: 'a read should be in flight');
      controller.stopDriveMode();
      expect(controller.startDriveMode(), isTrue);
      source.release();
      await tester.pump();
    }

    // Before the fix each loop outlived its stop and ran beside the newer
    // ones: four loops here, four times the requests.
    final after = await requestsInOneSecond();
    expect(after, inInclusiveRange(single - 1, single + 1),
        reason: 'more than one drive loop is running');

    // The same for a toggle between two reads (the loop asleep, not reading).
    controller.stopDriveMode();
    expect(controller.startDriveMode(), isTrue);
    expect(await requestsInOneSecond(),
        inInclusiveRange(single - 1, single + 1));

    // Stopped means stopped: no loop is left to send anything.
    controller.stopDriveMode();
    await controller.disconnect();
    await tester.pump(const Duration(seconds: 1));
    final end = source.requests;
    await tester.pump(const Duration(seconds: 1));
    expect(source.requests, end);
    controller.dispose();
  });

  test('a vehicle without motor signals has no drive extras', () async {
    final set = SignalSet.parse(
        File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync());
    final controller = AppController(repository: _InMemoryRepo(set));
    final lyriq = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');
    await controller.connectWithSource(SimulatedLyriqSource(), lyriq);
    expect(controller.hasDriveExtras, isFalse);
    expect(controller.driveExtraReadings, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await controller.disconnect();
    controller.dispose();
  });

  test('drive mode refuses a vehicle without a pack-current signal', () async {
    // BMW set HAS a pack-current command; strip it to simulate a vehicle
    // without one.
    final full = SignalSet.parse(
        File('signalsets/BMW-330e-2018/v02.json').readAsStringSync());
    final json = File('signalsets/BMW-330e-2018/v02.json').readAsStringSync();
    final stripped =
        SignalSet.parse(json.replaceAll('HVBAT_CURRENT', 'X_NOPE'));
    expect(full.signalsById.containsKey('HVBAT_CURRENT'), isTrue);

    final controller = AppController(repository: _InMemoryRepo(stripped));
    final bmw = SignalSetRepository.catalogue
        .firstWhere((v) => v.id == 'BMW-330e-2018');
    await controller.connectWithSource(SimulatedBmwSource(), bmw);

    expect(controller.startDriveMode(), isFalse);
    expect(controller.driveModeActive, isFalse);

    await controller.disconnect();
    controller.dispose();
  });
}
