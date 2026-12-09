/// Signal set v03: the DME's (address 12) 12 V data, replayed from the
/// on-vehicle captures through the full ELM -> ISO-TP -> UDS -> formula
/// path. Field names and value ranges come from BMW's job documentation for
/// the DME 8xx family (see docs/bmw-330e-aux-battery-registration.md); the
/// values are not cross-checked against another tool except the voltage.
library;

import 'dart:io';

import 'package:obd_battery_diagnostics/engine/diagnostics_client.dart';
import 'package:obd_battery_diagnostics/engine/signal_set.dart';
import 'package:obd_battery_diagnostics/transport/data_source.dart';
import 'package:test/test.dart';

/// The payload bytes of `22<did> -> ..` in a capture.
List<int> captured(String file, String did) {
  final line = File('captures/$file')
      .readAsLinesSync()
      .firstWhere((l) => l.trimLeft().startsWith('22$did -> '));
  return [
    for (final h in line.split('->')[1].trim().split(' '))
      int.parse(h, radix: 16)
  ];
}

/// UDS message -> ELM lines on 612 with BMW extended addressing.
String frame(List<int> msg) {
  String line(List<int> b) =>
      '612 ${b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ')}';
  if (msg.length <= 6) return '${line([0xF1, msg.length, ...msg])}\r>';
  final lines = [
    line([0xF1, 0x10 | (msg.length >> 8), msg.length & 0xFF, ...msg.take(5)])
  ];
  var seq = 1;
  for (var i = 5; i < msg.length; i += 6) {
    lines.add(line([0xF1, 0x20 | (seq++ & 0x0F), ...msg.skip(i).take(6)]));
  }
  return '${lines.join('\r')}\r>';
}

void main() {
  final set = SignalSet.parse(
      File('signalsets/BMW-330e-2018/v03.json').readAsStringSync());

  Future<Map<String, double>> read(String file, String did) async {
    final d = int.parse(did, radix: 16);
    final source = ReplaySource({
      '22$did': frame([0x62, d >> 8, d & 0xFF, ...captured(file, did)])
    });
    await source.connect();
    final command = set.commands
        .singleWhere((c) => c.eax == '12' && c.payload.toUpperCase() == did);
    return {
      for (final r in await DiagnosticsClient(source, set).read(command))
        r.signal.id: r.value
    };
  }

  test('409D: all four top-ups, with odometer and spacing', () async {
    final v = await read('bmw_dme_2026-11-08.txt', '409D');
    // The v02 signals are unchanged.
    expect(v['LVBAT_SOC_PARK'], 99.5);
    expect(v['LVBAT_TOPUP_KM'], 77624);
    expect(v['LVBAT_TOPUP_SOC_START'], 66.0);
    expect(v['LVBAT_TOPUP_SOC_END'], 73.5);

    expect(v['LVBAT_PARK_KM'], 77698); // the odometer that day
    expect(v['LVBAT_TOPUP2_KM'], 76893);
    expect(v['LVBAT_TOPUP3_KM'], 76871);
    expect(v['LVBAT_TOPUP4_KM'], 76832);

    // Days between the top-up's start and the last park (header clock).
    expect(v['LVBAT_TOPUP_AGO'], closeTo(14.62, 0.01));
    expect(v['LVBAT_TOPUP2_AGO'], closeTo(116.25, 0.01));
    expect(v['LVBAT_TOPUP3_AGO'], closeTo(118.82, 0.01));
    expect(v['LVBAT_TOPUP4_AGO'], closeTo(131.92, 0.01));

    // Days parked before the top-up began.
    expect(v['LVBAT_TOPUP_WAIT'], closeTo(6.29, 0.01));
    expect(v['LVBAT_TOPUP2_WAIT'], closeTo(0.99, 0.01));
    expect(v['LVBAT_TOPUP3_WAIT'], closeTo(1.73, 0.01));
    expect(v['LVBAT_TOPUP4_WAIT'], closeTo(1.15, 0.01));

    expect(v['LVBAT_TOPUP3_SOC_START'], 59.0);
    expect(v['LVBAT_TOPUP3_SOC_END'], 68.0);
  });

  test('409D a week later: same records, a week further back', () async {
    final v = await read('bmw_2026-11-15.txt', '409D');
    expect(v['LVBAT_PARK_KM'], 77753);
    expect(v['LVBAT_TOPUP_KM'], 77624);
    expect(v['LVBAT_TOPUP_AGO'], closeTo(21.57, 0.01));
    expect(v['LVBAT_TOPUP_WAIT'], closeTo(6.29, 0.01));
  });

  test('402B: battery sensor voltage, current, temperature', () async {
    final v = await read('bmw_dme_2026-11-08.txt', '402B');
    // J1979 0142 read 14.560 V in the same session.
    expect(v['LVBAT_VOLTAGE'], closeTo(14.574, 0.001));
    expect(v['LVBAT_CURRENT'], closeTo(-0.32, 0.001));
    expect(v['LVBAT_TEMP'], 15.0);
  });

  test('4022: registration odometer and Ah since', () async {
    final a = await read('bmw_dme_2026-11-08.txt', '4022');
    expect(a['LVBAT_REGISTERED_KM'], 77690);
    expect(a['LVBAT_AH_IN'], 0);
    expect(a['LVBAT_AH_OUT'], 1);
    final b = await read('bmw_2026-11-15.txt', '4022');
    expect(b['LVBAT_REGISTERED_KM'], 77690);
    expect(b['LVBAT_AH_IN'], 8);
    expect(b['LVBAT_AH_OUT'], 13);
  });

  test('5736 / 5732: the under-bonnet battery sensor (read 2026-12-08)',
      () async {
    final source = ReplaySource({
      '225736': frame([0x62, 0x57, 0x36, 0x39, 0x73]),
      '225732': frame([0x62, 0x57, 0x32, 0x27, 0x0C]),
    });
    await source.connect();
    final client = DiagnosticsClient(source, set);
    Future<double> one(String did) async => (await client.read(set.commands
            .singleWhere((c) => c.eax == '12' && c.payload == did)))
        .single
        .value;
    // 409C read 14.70 V in the same session.
    expect(await one('5736'), closeTo(14.707, 0.0005));
    expect(await one('5732'), closeTo(-0.08, 0.0005));
  });

  test('40B5: battery ageing record, overall SoH not yet set', () async {
    expect(captured('bmw_2026-11-15.txt', '40B5').length, 22);
    final v = await read('bmw_2026-11-15.txt', '40B5');
    // FF = -1 = no value yet: dropped, not shown as -1 %.
    expect(v.containsKey('LVBAT_SOH'), isFalse);
    expect(v.containsKey('LVBAT_SOH_QUALITY'), isFalse);
  });

  test('409C: the under-bonnet battery charger', () async {
    final a = await read('bmw_dme_2026-11-08.txt', '409C');
    expect(a['AUXBAT_CHARGER_VOLTAGE'], closeTo(14.30, 0.001));
    expect(a['AUXBAT_CHARGER_TARGET'], closeTo(14.3, 0.001));
    expect(a['AUXBAT_CHARGER_CURRENT'], closeTo(1.476, 0.001));
    final b = await read('bmw_2026-11-15.txt', '409C');
    expect(b['AUXBAT_CHARGER_CURRENT'], closeTo(0.272, 0.001));
  });
}
