/// The 2026-11-28 Lyriq drive, recorded by the app on the phone
/// (captures/20261128-*_Cadillac-Lyriq-2025_session.txt), replayed poll by
/// poll through the v03 signal set. These are the readings v03 was built
/// from: 2429 moving against the current, 434F at raw 0x60 with the car on,
/// 4127 live until the car is off, 4149 held through the drive. The second
/// group replays the Pi logger's 2026-11-29 charge (captures/chg75_*):
/// 4149 is not the pilot, 451D is not SOH, and the one 0x64 event.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:obd_battery_diagnostics/transport/recording_source.dart';

void main() {
  final set = SignalSet.parse(
      File('signalsets/Cadillac-Lyriq-2025/v03.json').readAsStringSync());

  List<RecordedExchange> session(String start) => Recording.parse(File(
          'captures/20261128-${start}_Cadillac-Lyriq-2025_session.txt')
      .readAsStringSync());

  /// The values of the first poll that starts at or after [time]. A poll
  /// starts at 416C, the first ECU 40 read of each cycle.
  Future<Map<String, double>> pollAt(
      List<RecordedExchange> rec, String time) async {
    final start = rec.indexWhere(
        (e) => e.command == '22416C' && e.time.compareTo(time) >= 0);
    expect(start, isNonNegative, reason: 'no poll after $time');
    final end = rec.indexWhere((e) => e.command == '22416C', start + 1);
    final source = ReplaySource({
      for (final e in rec.sublist(start, end < 0 ? rec.length : end))
        if (!e.isAdapterCommand && e.reply != null) e.command: e.response,
    });
    await source.connect();
    final readings = await DiagnosticsClient(source, set).readAll();
    return {for (final r in readings.entries) r.key: r.value.value};
  }

  group('2026-11-28 drive', () {
    final first = session('125150');
    final second = session('143539');
    final third = session('144756');

    test('2429 moves against the current, so it is not a pack voltage',
        () async {
      final regen = await pollAt(first, '12:53:10');
      expect(regen['HVBAT_CURRENT'], closeTo(-154.75, 0.01));
      expect(regen['WHEEL_SPEED_FL'], 28);
      expect(regen['HVBAT_2429'], closeTo(313.94, 0.01)); // charging, yet lower

      final accel = await pollAt(second, '14:36:16');
      expect(accel['HVBAT_CURRENT'], closeTo(145.8, 0.01));
      expect(accel['HVBAT_2429'], closeTo(367.64, 0.01)); // discharging, higher

      final rest = await pollAt(first, '12:55:40');
      expect(rest['HVBAT_2429'], closeTo(352.09, 0.01)); // the at-rest value
    });

    test('434F reads raw 0x60 with the car on and 0x46 parked', () async {
      final driving = await pollAt(second, '14:36:16');
      expect(driving['HVBAT_TEMP_434F'], 0x60); // was "56 C" as byte - 40
      expect(driving['HVBAT_TEMP_3'], closeTo(27.03, 0.01)); // 40E5
      // Parked for the charge: the 0x46 of nearly every charge sample.
      final parked = await pollAt(third, '14:53:00');
      expect(parked['HVBAT_TEMP_434F'], 0x46);
    });

    test('4127 is live with the car on and reads 0x0418 once it is off',
        () async {
      expect((await pollAt(first, '12:51:52'))['HVBAT_THERMAL_SETPOINT'],
          closeTo(19.28, 0.01));
      expect((await pollAt(second, '14:36:16'))['HVBAT_THERMAL_SETPOINT'],
          closeTo(7.69, 0.01));
      // Car off at 12:55:26: the value every earlier (charging) capture saw.
      expect((await pollAt(first, '12:55:30'))['HVBAT_THERMAL_SETPOINT'],
          closeTo(32.75, 0.001));
    });

    test('4149 holds 38.8 A through the drive and changes at the plug-in '
        '(it is not the pilot: 16.0 A while charging at ~24 A DC)',
        () async {
      expect((await pollAt(first, '12:53:10'))['EVSE_PILOT_CURRENT'],
          closeTo(38.8, 0.001));
      expect((await pollAt(third, '14:48:31'))['EVSE_PILOT_CURRENT'],
          closeTo(38.8, 0.001));
      expect((await pollAt(third, '14:53:00'))['EVSE_PILOT_CURRENT'],
          closeTo(16.4, 0.001));
    });

    test('416C-E read 0 or ~51 V and do not follow a 201 A regen', () async {
      final regen = await pollAt(third, '14:48:31');
      expect(regen['HVBAT_CURRENT'], closeTo(-201.25, 0.01));
      expect(regen['HVBAT_MODULE_V_1'], 0);
      final stopped = await pollAt(first, '12:55:00');
      expect(stopped['HVBAT_MODULE_V_1'], closeTo(51.14, 0.01));
    });

    test('J1979 never answered on 7DF; v03 asks ECU 17 on 18DB33F1', () {
      final j1979 = first.where((e) => e.command == '010D').toList();
      expect(j1979, isNotEmpty);
      expect(j1979.every((e) => e.hdr == '7DF' && e.reply == 'NO DATA'),
          isTrue);
      final speed = set.commands.firstWhere(
          (c) => c.signals.any((s) => s.id == 'VEHICLE_SPEED'));
      expect(speed.hdr, '18DB33F1');
      expect(speed.rax, '18DAF117');
    });
  });

  group('2026-11-29 charge (Pi logger)', () {
    // One line per sample: "HH:MM:SS 17.2414=<reply> 4149=<reply> ...".
    final lines = File('captures/chg75_2026-11-29.txt')
        .readAsLinesSync()
        .where((l) => RegExp(r'^\d\d:\d\d:\d\d ').hasMatch(l))
        .toList();

    Map<String, String> replies(String time) {
      final line = lines.firstWhere((l) => l.startsWith(time));
      return {
        for (final m in RegExp(r'(\S+?)=(\S+)').allMatches(line.substring(9)))
          m.group(1)!.replaceFirst('17.', ''): m.group(2)!,
      };
    }

    Future<Map<String, double>> sample(String time) async {
      final source = ReplaySource({
        for (final MapEntry(:key, :value) in replies(time).entries)
          '22$key': '$value\r>',
      });
      await source.connect();
      final readings = await DiagnosticsClient(source, set).readAll();
      return {for (final r in readings.entries) r.key: r.value.value};
    }

    test('4149 reads 9.6 A while the pack takes ~23 A: not the pilot',
        () async {
      final mid = await sample('12:29:21');
      expect(mid['HVBAT_CURRENT'], closeTo(-22.75, 0.01));
      expect(mid['EVSE_PILOT_CURRENT'], closeTo(9.6, 0.001));
    });

    test('451D reads 41 while charging, with capacity measured at 94 %',
        () async {
      expect((await sample('12:29:21'))['HVBAT_451D'], 41);
    });

    test('434F, 443C and 4441 read 0x64 together for one sample', () async {
      String byte(Map<String, String> r, String did) =>
          r[did]!.substring(r[did]!.indexOf('62$did') + 6);
      final event = replies('15:08:18');
      expect(byte(event, '443C'), '64');
      expect(byte(event, '4441'), '64');
      expect((await sample('15:08:18'))['HVBAT_TEMP_434F'], 0x64);
      final next = replies('15:09:03');
      expect(byte(next, '443C'), '00');
      expect((await sample('15:09:03'))['HVBAT_TEMP_434F'], 0x46);
    });

    test('44C0 as raw - 40 falls with the coolant at a block refresh',
        () async {
      final before = await sample('11:06:51');
      final after = await sample('12:29:21');
      expect([for (var i = 1; i <= 4; i++) before['HVBAT_44C0_$i']],
          [26, 25, 20, 19]);
      expect([for (var i = 1; i <= 4; i++) after['HVBAT_44C0_$i']],
          [23, 24, 18, 18]);
      expect(after['HVBAT_TEMP_3']!, lessThan(before['HVBAT_TEMP_3']!));
    });
  });
}
