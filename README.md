# OBD Battery Diagnostics

A cross-platform (Flutter) app that connects to a vehicle's OBD-II port via a BLE ELM327 adapter and retrieves **detailed BMS / high-voltage battery diagnostics** — state of charge, state of health, pack voltage/current, per-cell voltages, module temperatures, cell balancing, cycle count, isolation resistance — then produces an exportable **battery health report**.

Primary targets are the **2018 BMW 330e (F30 PHEV)** and **2025 Cadillac Lyriq (GM Ultium)**, but the design is **vehicle-agnostic**: all vehicle-specific knowledge lives in data (JSON signal sets), not code.

> **Read-only by design.** The app only issues diagnostic *read* requests (UDS `0x22`/`0x19`, J1979 mode 01). It never writes to, codes, or clears any ECU.

## Why it's more than a PID reader

Standard OBD-II (SAE J1979) only exposes generic engine PIDs. Real BMS data lives behind **manufacturer-specific UDS (ISO 14229) service `0x22` "Read Data By Identifier"** requests addressed to the battery ECU, carried over **ISO-TP (ISO 15765-2)** framing. BMW's dealer tool ISTA reads the SME (BMW's BMS) exactly this way. So this app is fundamentally a **UDS-over-ISO-TP client** driven by a per-vehicle signal database.

## Architecture

```
UI (Flutter)            live dashboard · report export · reverse-engineering toolkit
Diagnostics Engine      signal-set loader (OBDb v3) · formula evaluator · battery health model
Protocol layer          J1979 · UDS 0x22/0x19 · ISO-TP (11 & 29-bit)
Transport (DataSource)  ElmBleSource (ELM327+BLE) · BmwCarDataSource (opt) · ReplaySource (tests)
```

The protocol + engine layers are **pure Dart** (no Flutter dependency) so they run under `dart test` in CI without a device or a car. Transport is abstracted behind a `DataSource` interface; a `ReplaySource` plays back recorded captures so the full decode path is testable offline.

## Signal sets

Per-vehicle JSON in [`signalsets/`](signalsets/), using the **[OBDb](https://github.com/OBDb) v3** schema (CC BY-SA 4.0) so existing community definitions can be imported directly. See [`signalsets/signalset.schema.json`](signalsets/signalset.schema.json).

- [`BMW-330e-2018/v03.json`](signalsets/BMW-330e-2018/v03.json) — the battery manager (SME), 12 V history from the engine ECU (DME) and motor signals (EME), read on the car over the OBD port. Layouts come from the BMW i3 (OBDb, OVMS) and BMW job documentation; signals without a cross-check carry a `?` on their unit. See [`docs/bmw-330e-sme.md`](docs/bmw-330e-sme.md).
- [`Cadillac-Lyriq-2025/v03.json`](signalsets/Cadillac-Lyriq-2025/v03.json) — J1979 baseline plus pack current (ECU 17 `2414`) and coolant temperatures (`40E5`/`40E6`) confirmed on the car; the other reads are marked unconfirmed. Consolidated DID map in [`docs/lyriq-did-map.md`](docs/lyriq-did-map.md). Per-cell data is gateway-blocked (see Status).
- [`Ford-F-150-Lightning-2022/v01.json`](signalsets/Ford-F-150-Lightning-2022/v01.json) and [`Ford-F-150-Hybrid-2021/v01.json`](signalsets/Ford-F-150-Hybrid-2021/v01.json) — imported from OBDb, not read on a truck by this project. See [`docs/obdb-imports.md`](docs/obdb-imports.md).

## Hardware

Any BLE ELM327 adapter works. Every on-vehicle reading so far, on both the BMW 330e (SME over extended addressing) and the Lyriq (29-bit CAN, multiframe ISO-TP, replies up to 173 bytes), came from a ~$20 **Viecar ELM327 v2.2 clone**; the app works around the clone's GATT and flow-control quirks. A higher-end STN-based adapter (**OBDLink CX/MX+**) is faster and holds its connection better, which helps drive mode and long sessions, but it does not unlock more data: the Lyriq's Battery System Manager is blocked by the car's gateway, not the adapter (see [`docs/lyriq-did-map.md`](docs/lyriq-did-map.md)). Clone caveats seen on the car: one Bluetooth connection at a time, an unreliable `ATRV` voltage readout, and 12 V drain if left plugged in.

## Prior art & credits

- [OBDb](https://github.com/OBDb) — community signal database & schema (CC BY-SA 4.0)
- [iternio/ev-obd-pids](https://github.com/iternio/ev-obd-pids) — ABRP PID lists & formula semantics (Apache-2.0)
- [JejuSoul/OBD-PIDs-for-HKMC-EVs](https://github.com/JejuSoul/OBD-PIDs-for-HKMC-EVs) — reference EV BMS reverse engineering
- [Ircama/ELM327-emulator](https://github.com/ircama/ELM327-emulator) — offline test harness

## Running it

```
flutter pub get
flutter test           # full suite, no device needed
flutter run            # on a connected iOS/Android device
```

No adapter or car? Tap **"Demo: BMW"** or **"Demo: Lyriq"** on the home screen — a
built-in simulated source feeds synthetic responses through the real
decode pipeline so the dashboard, report, and PDF/CSV/JSON export all work.

## Status

Working end-to-end in software **and read on-vehicle** on the Cadillac Lyriq
and the BMW 330e. Detailed, current state lives in
[`docs/lyriq-did-map.md`](docs/lyriq-did-map.md) and
[`docs/on-vehicle-validation.md`](docs/on-vehicle-validation.md).

Done and tested (offline): ISO-TP + UDS + J1979 protocol layer · DoIP/ENET
transport · OBDb-format signal engine · battery-health model + PDF/CSV/JSON
report · coulomb-counting capacity test (charge sessions) · time-series logging
· reverse-engineering DID scanner + correlation identification · BLE transport
(`flutter_reactive_ble`, with clone-adapter workarounds) · Flutter UI (connect /
dashboard / report / capacity / scanner / terminal) · two-vehicle garage
dashboard · BMW CarData scaffold (feature-flagged).

Confirmed on-vehicle:
- **Cadillac Lyriq** — pack current (ECU 17, DID `2414`) and coolant
  temperatures (`40E5`/`40E6`) confirmed; usable capacity measured with the
  coulomb-counting capacity test (~100 % in Sep 2026; 94 % on the 41→75 %
  charge of 2026-11-29, 91–97 % allowing for dash rounding). No live pack
  voltage is exposed: `2429`, first read as the nominal voltage, moves with
  acceleration. Signals contributed upstream as
  [OBDb/Cadillac-LYRIQ#14](https://github.com/OBDb/Cadillac-LYRIQ/pull/14),
  with corrections in #25 and #37.
- **BMW 330e** — J1979 PIDs and the SME battery manager (extended address
  `07`) both read over the OBD port (2026-11-08, ~$20 clone adapter): SOC and
  its window, current, cell temperatures, cell voltage and SoC min/max/avg,
  SOH 83 % (BMW i3 layout, not ground-truthed). The SME, DME and EME also
  answer while the car is plugged in and charging. See
  [`docs/bmw-330e-sme.md`](docs/bmw-330e-sme.md).
- **Ford F-150 Lightning and PowerBoost hybrid** — imported from OBDb; not
  yet read on a truck.

Known hard limits (proven on-vehicle, not fixable in software):
- The Lyriq's central gateway **filters UDS requests to ECU CB** (Battery
  System Manager) while bridging its J1979 traffic — so per-cell BSM data needs
  bus access behind the gateway, not a better adapter. A hidden ECU `53` exists
  but is security-locked. See the root-cause analysis in
  [`docs/lyriq-did-map.md`](docs/lyriq-did-map.md).
- BMW SME data will likely require a BMW-specific access path (e.g. ENET/DoIP
  or BMW CarData) rather than generic OBD-port UDS.
