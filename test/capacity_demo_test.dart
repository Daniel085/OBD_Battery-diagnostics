/// A capacity test run in demo mode stays in the demo. Before, the one test
/// slot and its file were shared: a demo result was saved like a real one,
/// and the next real session wrote it into that car's SoH history and report
/// (team review 2026-12-01, bug 4).
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:obd_battery_diagnostics/app/app_controller.dart';
import 'package:obd_battery_diagnostics/app/capacity_test_store.dart';
import 'package:obd_battery_diagnostics/app/signal_set_repository.dart';
import 'package:obd_battery_diagnostics/engine/capacity_test.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/engine/soh_history.dart';
import 'package:obd_battery_diagnostics/transport/simulated_source.dart';
import 'package:obd_battery_diagnostics/ui/capacity_screen.dart';

import 'wait_until.dart';

final _lyriq = SignalSetRepository.catalogue
    .firstWhere((v) => v.id == 'Cadillac-Lyriq-2025');
final _bmw =
    SignalSetRepository.catalogue.firstWhere((v) => v.id == 'BMW-330e-2018');

/// Both vehicles from their bundled signal sets, without the asset bundle.
class _Repo implements SignalSetRepository {
  @override
  Future<SignalSet> load(VehicleEntry entry) async =>
      SignalSet.parse(File(entry.assetPath).readAsStringSync());
}

/// The real store in a temp directory, counting what the app asks of it.
class _CountingStore extends CapacityTestStore {
  final File file;
  int saved = 0;
  int saving = 0;
  int cleared = 0;

  _CountingStore(Directory dir)
      : this._(File('${dir.path}/capacity_test.json'));
  _CountingStore._(this.file) : super(() async => file);

  @override
  Future<void> save(CapacityTestSession session) async {
    saving++;
    try {
      await super.save(session);
    } finally {
      saving--;
      saved++;
    }
  }

  @override
  Future<void> clear() async {
    cleared++;
    await super.clear();
  }

  /// What is on disk now; null with no file or one that is being replaced.
  Map<String, dynamic>? get stored {
    try {
      return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    } on Object {
      return null;
    }
  }
}

/// An hour's charge at 20 A between two dash readings: enough for a result.
void _charge(AppController c) {
  final test = c.capacityTest!;
  final start = DateTime.now().subtract(const Duration(hours: 2));
  test.addSample(start, -20);
  test.addSample(start.add(const Duration(hours: 1)), -20);
  test.addSample(start.add(const Duration(hours: 1, seconds: 1)), 0);
  c.setCapacitySoc(start: 40, end: 60);
  c.finishCapacityTest();
}

Future<void> _firstPoll(AppController c, String id) =>
    waitUntil(() => c.latest.containsKey(id), what: 'the first poll ($id)');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late _CountingStore store;
  late AppController controller;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('capacity_demo');
    store = _CountingStore(dir);
    controller = AppController(repository: _Repo(), capacityStore: store);
  });
  tearDown(() async {
    controller.dispose();
    // The app does not wait for its saves; let them land before the
    // directory goes.
    await waitUntil(() => store.saving == 0, what: 'saves in flight');
    dir.deleteSync(recursive: true);
  });

  test('a demo test demos, is never stored, and is gone in a real session',
      () async {
    await controller.connectWithSource(SimulatedLyriqSource(), _lyriq,
        demo: true);
    controller.startCapacityTest();
    _charge(controller);
    // In the demo it works like the real thing, report included.
    expect(controller.capacityTest!.analyze().sohPct, isNotNull);
    expect(controller.buildReport().metrics['measured_soh_percent'], isNotNull);
    await _firstPoll(controller, 'HVBAT_CURRENT');
    await controller.disconnect();

    expect(store.saved, 0, reason: 'a demo test was written to the store');
    expect(store.file.existsSync(), isFalse);
    expect(controller.sohHistory.entries, isEmpty);

    // The real car, same app run (the simulator stands in for it).
    await controller.connectWithSource(SimulatedBmwSource(), _bmw);
    expect(controller.isDemo, isFalse);
    // Wait until this session has written its own SoH into the history, so
    // a measured figure would have been written by now too.
    await waitUntil(
        () => controller.sohHistory
            .series(_bmw.id, SohSource.reported)
            .isNotEmpty,
        what: 'the real session to record its reported SoH');
    expect(controller.capacityTest, isNull);
    expect(controller.sohHistory.series(_bmw.id, SohSource.measured), isEmpty);
    expect(controller.sohHistory.entries, hasLength(1));
    expect(
        controller
            .buildReport()
            .metrics
            .keys
            .where((k) => k.startsWith('measured_')),
        isEmpty);
    await controller.disconnect();
    expect(store.saved, 0);
  });

  test('a demo neither shows, feeds nor discards a real test', () async {
    await controller.connectWithSource(SimulatedBmwSource(), _bmw);
    controller.startCapacityTest();
    final real = controller.capacityTest!;
    expect(real.vehicle, _bmw.id);
    await waitUntil(() => real.samples.isNotEmpty,
        what: 'the real test to get its first sample');
    await controller.disconnect();
    final samples = real.samples.length;
    // Two saves so far (at the start, with the first sample), both landed.
    await waitUntil(
        () =>
            store.saved == 2 &&
            (store.stored?['samples'] as List?)?.length == samples,
        what: 'the real test to be saved');
    final onDisk = store.file.readAsStringSync();

    await controller.connectWithSource(SimulatedLyriqSource(), _lyriq,
        demo: true);
    expect(controller.capacityTest, isNull,
        reason: 'the real test must not show as the demo\'s');
    controller.startCapacityTest();
    final demo = controller.capacityTest!;
    expect(demo, isNot(same(real)));
    await waitUntil(() => demo.samples.isNotEmpty,
        what: 'the demo test to get its first sample');
    controller.discardCapacityTest();
    expect(controller.capacityTest, isNull);
    await controller.disconnect();

    expect(real.samples, hasLength(samples),
        reason: 'simulated current was fed into the real test');
    expect(store.cleared, 0, reason: 'the demo deleted the real test');
    expect(store.file.readAsStringSync(), onDisk);

    // Back on the car: the real test is there again, as it was.
    await controller.connectWithSource(SimulatedBmwSource(), _bmw);
    expect(controller.capacityTest, same(real));
    await controller.disconnect();
  });

  test('a real test is saved with its vehicle and survives a restart',
      () async {
    await controller.connectWithSource(SimulatedBmwSource(), _bmw);
    controller.startCapacityTest();
    _charge(controller);
    await waitUntil(() => store.stored?['finishedAt'] != null,
        what: 'the finished test to be on disk');
    await controller.disconnect();
    expect(store.stored, containsPair('vehicle', _bmw.id));

    final restarted = AppController(repository: _Repo(), capacityStore: store);
    addTearDown(restarted.dispose);
    await restarted.restoreCapacityTest();
    expect(restarted.capacityTest?.vehicle, _bmw.id);
    expect(restarted.capacityTest!.analyze().sohPct, isNotNull);
  });

  test('a result saved before tests carried their vehicle is not used',
      () async {
    // What the earlier version left on the phone, after a demo or a real
    // test alike: a result with nothing to say which car it was run on.
    final old = CapacityTestSession(
        startedAt: DateTime.now().subtract(const Duration(days: 3)))
      ..socStartPct = 40
      ..socEndPct = 60
      ..addSample(DateTime.utc(2026, 11, 29, 8), -20)
      ..addSample(DateTime.utc(2026, 11, 29, 9), -20)
      ..finish();
    expect(old.analyze().sohPct, isNotNull);
    final legacy = jsonEncode(old.toJson()..remove('vehicle'));
    store.file.writeAsStringSync(legacy);

    await controller.restoreCapacityTest();
    expect(controller.capacityTest, isNull);

    await controller.connectWithSource(SimulatedBmwSource(), _bmw);
    await waitUntil(
        () => controller.sohHistory
            .series(_bmw.id, SohSource.reported)
            .isNotEmpty,
        what: 'the real session to record its reported SoH');
    expect(controller.capacityTest, isNull);
    expect(controller.sohHistory.series(_bmw.id, SohSource.measured), isEmpty);
    expect(
        controller
            .buildReport()
            .metrics
            .keys
            .where((k) => k.startsWith('measured_')),
        isEmpty);
    await controller.disconnect();
    // Not used, but not deleted either.
    expect(store.file.readAsStringSync(), legacy);
  });

  testWidgets('the capacity screen says a demo test is not kept',
      (tester) async {
    Future<void> show() async {
      await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
        value: controller,
        child: const MaterialApp(home: CapacityScreen()),
      ));
      await tester.pump();
    }

    await tester.runAsync(() => controller
        .connectWithSource(SimulatedLyriqSource(), _lyriq, demo: true));
    await show();
    expect(find.text('Demo: simulated charge'), findsOneWidget);
    expect(find.textContaining('this one is not saved'), findsOneWidget);

    // Still said once the test is running.
    await tester.tap(find.text('Start capacity test'));
    await tester.pump();
    expect(find.text('Start capacity test'), findsNothing);
    expect(controller.capacityTest, isNotNull);
    expect(find.text('Demo: simulated charge'), findsOneWidget);

    // A real connection: no demo note, and the demo's test is not there.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await controller.disconnect();
      await controller.connectWithSource(SimulatedLyriqSource(), _lyriq);
    });
    await show();
    expect(find.text('Demo: simulated charge'), findsNothing);
    expect(find.text('Start capacity test'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(controller.disconnect);
  });
}
