# On-vehicle validation checklist

The software path is complete and tested offline. These steps confirm it against
real vehicles and turn the "inferred / unconfirmed" signals into trusted ones.
Do all of this with the vehicle **stationary, in a safe location**, ignition on.

## BMW 330e (2018, F30)

**Status (2026-12):** the SME answers over the OBD port and the i3-derived
layouts were read on the car (2026-11-08 onwards): SOC and window, current
(sign checked on a charge), cell temperatures, cell voltage and SoC
min/max/avg, pack voltage `DD66`. Details and reference values:
`docs/bmw-330e-sme.md`. The current signal set is
`signalsets/BMW-330e-2018/v03.json`. Still open:

- [ ] SOH (83 %) against a second source; the 2026-11-15 charge supports it
      (16.2 Ah per 100 % SOC) but there is no ground truth.
- [ ] A per-cell voltage DID.
- [ ] Motor speed with the car in Ready at a standstill (raw `27 10` means
      the -5000 rpm offset applies, `00 00` that it does not), then moving.
- [ ] The `?`-marked SME ageing signals and DME 12 V history against a
      second tool; `HVBAT_AH_DISCHARGED` against integrated current.
- [ ] Drive mode's shorter reply waits (`fastTiming`) on the car.

To re-check a layout: run `tools/bmw-sme-probe/sme_probe.py` on the Pi, or
the app's Signal check, and compare with `docs/bmw-330e-sme.md`. If a field
is shifted or mis-scaled, correct it in a new signal-set version and note
the provenance.

## Cadillac Lyriq (2025, Ultium)

Pack current (`2414`) and the coolant temperatures (`40E5`/`40E6`) are
confirmed; see `docs/lyriq-did-map.md` for every read and its standing. The
Battery System Manager (ECU CB) is filtered by the gateway, so cell-level
data is not reachable from the OBD port. What is left is discovery:

1. Any BLE ELM327 works (ours is a ~$20 clone); an **OBDLink CX/MX+** is
   faster and holds the link better. Select **Cadillac Lyriq**.
2. Confirm the J1979 baseline (speed `010D`, 12V `0142`) responds — proves the
   transport works.
   On this 29-bit car they answer on functional `18DB33F1` from ECU 17, not
   on `7DF` (signal set v03).
   **Keep the phone unlocked with the app in front** for the whole session:
   a locked phone suspends the app and the recording stops (2026-11-28:
   every recording stopped ~30 s after the car was switched off). Use the
   dashboard's **Note** button to mark highway, hard acceleration, plug-in
   and so on.
3. Open the **DID Scanner**, enable **29-bit CAN**, set the GM battery-ECU
   tester/response ids, and sweep DID ranges in blocks. Record responders.
4. Log candidate DID values while reading SOC % off the car's display; use the
   correlation ranking (see `docs/reverse-engineering.md`) to identify SOC first,
   then voltage/current/temps.
5. Solve scaling, promote confirmed signals from `_unconfirmed_hv_bms` into
   `commands`, and contribute the set upstream to OBDb (CC BY-SA).

## Adapter GATT note

If the app connects but no notifications arrive, the adapter likely uses a
different GATT layout. Try the Nordic-UART config
(`ElmBleConfig.nordicUart()`) vs the default FFE0/FFE1 clone layout in
`lib/transport/elm_ble_source.dart`.

## Ford F-150 Lightning and PowerBoost hybrid (imported from OBDb)

Not yet read on a vehicle by this project. First-session checklist and what
is confirmed by whom: `docs/obdb-imports.md`.

- [ ] Lightning: connects, full poll completes, time per poll noted
- [ ] Lightning: `HVBAT_CURRENT` negative on charge, positive on load
- [ ] Lightning: displayed SOC and odometer match the dash
- [ ] Lightning: requests OBDb marks `fcm1` answer on our adapter
- [ ] Hybrid: signal check run in Ready, report saved under `captures/`
- [ ] Hybrid: which `7E4` battery requests answer at all
- [ ] Hybrid: DID sweep `7E4` `4800`–`49FF` saved
- [ ] Hybrid: charge level vs dash, current sign, then drop the `?` marks

