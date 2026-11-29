# Cadillac Lyriq — consolidated DID map

Master reference combining **our on-vehicle RE** (ECU 40) with the **community
OBDb/Cadillac-LYRIQ** definitions (ECU CB, 1D, and others). All 29-bit, protocol
7 (`ATSP7`). Request `18DA<ecu>F1`, response `18DAF1<ecu>`, functional `18DB33F1`.

Sources: OBDb/Cadillac-LYRIQ test cases (github.com/OBDb) + our Pi captures.
Formulas marked ✓ are derived from OBDb sample response/value pairs or confirmed
on our vehicle; ⚠ = ours, hypothesis.

## ⚠️ The ECU CB gateway limitation (root cause found)

**ECU CB (BSM — Battery System Manager) is blocked at the gateway for UDS.**
Proven on-vehicle by comparing who answers each request type:

| Request | CB answers? |
| --- | --- |
| `0100` (J1979 mode 01, functional) | ✅ **yes** |
| `22F190` / any `22xxxx` (UDS) | ❌ **no** |

So the vehicle's central gateway **bridges legislated OBD (J1979) frames to/from
CB but filters UDS (service 0x22) requests to it.** This is not an adapter defect
and is **not fixable via AT headers/flow-control/session** (12+ combinations
tried) — a better ELM327 (OBDLink CX) won't change it either, because the block
is on the *request type through the gateway*, not the adapter.

The OBDb `DACB.*` SOC/cell captures therefore came from a tool that bypasses the
gateway (different OBD pin / internal bus tap / GM MDI2), not a standard
OBD-port ELM327. Reaching CB needs bus access behind the gateway (hardware), not
software.

**Workaround:** SOC can be estimated from the confirmed **pack voltage**
(`1D.2233E5`) via the Ultium voltage↔SOC curve (≈268 V at 0%, ≈400 V at 100%),
so CB is not strictly required for a useful SOC readout.

## Battery — ECU CB (DACB) — the canonical BMS (gateway-blocked for UDS)

| Signal | DID | Formula | Source |
| --- | --- | --- | --- |
| **SOC (standard)** | `222B43` | `byte[0] / 255 × 100` % | ✓ OBDb (exact on 5 samples) |
| **SOC (high-def)** | `2227C6` | `u16 / 65535 × 100` % | ✓ OBDb (consistent w/ std) |
| **Cell V avg** | `222AF5` | `u16[0] / 10000` V (~3.75 V) | ✓ OBDb |
| **Cell V max** | `222AF5` | next u16 / 10000 V | ✓ OBDb (offset TBC on-car) |
| **Cell V min** | `222AF5` | next u16 / 10000 V | ✓ OBDb (offset TBC on-car) |

Response examples: `222B43` → `18DAF1CB101D622B43 87 00 86 …` (0x87=135 → 52.94%);
`2227C6` → `18DAF1CB056227C6 83B7` (→ 51.45%); `222AF5` (multiframe) →
`…622AF5 9270 …` (0x9270 = 3.749 V).

## Battery — ECU 1D (DA1D)

| Signal | DID | Formula | Source |
| --- | --- | --- | --- |
| **Pack voltage** | `2233E5` | TBD (read on-car; expect ~355–400 V) | community (formula unread) |

## ECU 17 (DA17) — pack current and 2429

| Signal | DID | Formula | Source |
| --- | --- | --- | --- |
| Pack current | `2414` | `s16 / 20` A, + = discharge | ✓ ours; −201…+174 A on the 2026-11-28 drive, sign matches acceleration and regen |
| Unknown voltage-like value | `2429` | `u16 / 64` V? | ✗ not the nominal voltage (v02 called it that). `0x5806` (352.09) at rest in every capture, but 313–393 V while driving: 383 V at +79 A, 314 V at −155 A. A pack's terminal voltage moves the other way. v03 renames it `HVBAT_2429`; the app uses `pack.nominalVoltage` (352.1) for kW |
| J1979 speed / 12 V | `010D` `0142` | standard | ⚠ answer on functional `18DB33F1` from ECU 17 (OBDb 2025 fixture; our 0100 scan). The app's v02 used `7DF`/`7E8`, which this 29-bit car never answers (NO DATA on every 11-28 poll). Fixed in v03, not yet read through the app |

## Battery — ECU 7E4 / 7EC (11-bit) = same as 29-bit ECU 40

OBDb lists these as documented-but-**uncaptured** (no test cases yet) — so reading
them on our car is NEW data worth contributing upstream. Address via 11-bit
(`ATSH 7E4`, no 29-bit) OR 29-bit `18DA40F1` (7E4↔40 are the same ECU).

| Signal | DID | Note |
| --- | --- | --- |
| **HV battery temperature** | `22434F` | We already read `434F`=0x46 (70) on ECU 40 — same ECU. Confirms mapping. |
| **AC/HV charging voltage + CURRENT** | `224368`–`22436C` | **The pack current we couldn't find** — a 5-DID block. Read while charging. |
| **Charge mode** | `224373` | enum |

## 96 CMU cell voltages — ECU 7E7 (11-bit)

OBDb: `224181`–`224240` = 96 individual cell/CMU voltages (documented, uncaptured).
These map to the `4181`–`4240` multiframe blocks we found on ECU 40 (mostly zero
when idle/not balancing). Read via `ATSH 7E7` (or 29-bit equivalent) when active.

## Battery — ECU 40 (DA40) — our on-vehicle RE

| Signal | DID(s) | Formula | Source |
| --- | --- | --- | --- |
| Not module voltages | `416C` `416D` `416E` | `u16 / 100` V (0 or ~51 V) | ✗ ours — froze at 51.08 V for 3 h of charging (2026-09-27); on the 2026-11-28/29 drives alternated 0 / 50.68–51.14 V and barely moved at ±290 A (r = 0.13 with current). Not live; v03 moves them out of the cells group |
| Temperatures (live) | `40E5` `40E6` | `u16 / 32` °C (~13–37 °C) | ✓ ours (moved through the 2026-09-27 charge). Coolant loop, not cells: after every car-off `40E6` rises ~3 °C/min and `40E5` falls until they meet (2026-11-28) |
| Live with the car on | `4127` | `u16 / 32` °C? | ⚠ 19.3 → 14.7, 8.4 → 7.7, 16.0 → 13.4 over the 2026-11-28 drives, 21.6–22.6 on 11-29; `0x0418` (32.75) within ~10 s of every car-off, which is all the earlier (charging) logs saw. One non-0418 sample during the 11-29 charge (13.8). Jumped 7.7 → 16.0 in 7 min, so probably not a plain temperature. Another 2025 (OBDb #24) read 7.31 / 7.56 |
| Latched (not live) | `4124` | `u16 / 32` °C? | ✗ `0x01A2` (13.06) on 09-24, 09-27, 11-14, 11-28 and 11-29 |
| BMS health index? | `451D` | `byte` | ✗ as SOH: 99 (Aug), 93 (Sep), **41 in every populated sample since 2026-11-28** (drives and the 11-29 charge) while the measured capacity is 94 %. Reads 0 on some charges (11-28). Meaning unknown; v03 takes it out of the SoH history |
| Not a temperature? | `434F` | raw byte (v02: `byte − 40` °C) | ✗ raw 0 = no value. `0x60` on 431 of 434 drive samples (11-29) and all of 11-28's, `0x46` parked and in nearly every charging sample, and **`0x64` for one sample at 15:08:18 on the 11-29 charge, in the same sample `443C` and `4441` read `0x64`**. Fell `0x5F` → `0x46` in 4 s when parking. Reads like a status / percent byte; the other 2025's "60 °C" (OBDb #24) is raw `0x64`. v03 shows it raw |
| Charge-related, held | `4149` | `u16 / 10` A? | ✗ not a pilot, live or held: 16.0 A while the pack took ~24 A (~8.5 kW) on 11-28 and 9.6 A all through the 11-29 charge; a 16 A pilot allows ~3.8 kW at 240 V. 38.8 A through every drive with nothing plugged in. Charges start at ~16 A and step once, in the same poll `416C` turns non-zero (09-14, 09-17: → 38.8; 09-27: → 9.6). The other 2025 (OBDb #24) read 90.8 A |
| Flag pair? | `443C` `4441` | byte | ⚠ 100 in Ready (2026-09-14/17); 0 while charging, except one sample at 15:08:18 on 11-29 (~3 min before the 75 % target stop) when both read 100 together with `434F` = `0x64` |
| Four temperatures? (SOC rejected) | `44C0` | `4 × u8`, raw − 40 °C? | ⚠ candidate. Not SOC: 57 flat for 9 h while 203.5 Ah went in (equals `441F` byte 0); 66/66/60/59 flat on 11-14. As raw − 40 it reads 17–26 °C in every log, the coolant range, with bytes 1–2 ~5 °C warmer than 3–4; on 11-29 it fell 26/25/20/19 → 23/24/18/18 while `40E5` fell 25.5 → 21. Changes only at block refreshes (with `441F`/`44C1`/`44C5`) and held overnight from the 11-28 charge, so a snapshot, not live. v03 reads it (unverified) to see it on a drive |
| SOC candidate (rejected) | `406E` | `byte` | ✗ jumped 35 → 44 parked (2026-08); read 30 → 32 while the pack charged ~59 → 75% (2026-11-14) |
| Energy counters (SOH?) | `415B` `415C` | `u32` | ⚠ ours |
| Per-cell/module blocks | `418D`–`4191`, `424A`–`424C` | multiframe arrays | ⚠ ours (needs ISO-TP) |

## 96 CMU cell voltages

OBDb documents `CADILLAC_HVBAT_CMU01_VOLT`…`CMU96_VOLT` (96 = the 96S pack). These
are the per-cell voltages — location is the multiframe `222AF5`-family / `424x`
blocks. DID/offset mapping still to pin down (many read zero unless balancing).

## HVAC / heat-pump — not accessible (hunted 2026-08-14)

Cabin climate / heat-pump telemetry is **not reachable** via the OBD port:

- **No HVAC ECU in the normal roster.** Only 6 modules answer the functional
  broadcast (17, 1D, 28, 40, 45, CB). None carry cabin-climate data.
- **A hidden ECU `53` exists** (physical `18DA53F1` / resp `18DAF153`) — it does
  *not* appear in the broadcast but acks tester-present (`3E00` → `7E00`). This
  is the likely HVAC/body module. **But it is locked:** rejects all ID DIDs
  (`7F 22 31`), rejects the extended session (`1003` → `7F 10 12`
  subFunctionNotSupported), and exposes no readable DIDs in the ranges swept. It
  needs authenticated (seed/key) diagnostic access we can't provide.
- OBDb documents **zero** HVAC/heat-pump DIDs for the Lyriq.

**What we do have of thermal management:** the battery **coolant-loop temps**
(`40.40E5`/`40E6` ≈ 21–24 °C) and pack temps — i.e. the loop the heat pump
regulates, just not the heat pump's own controls.

## Other useful (non-battery) DIDs from OBDb

- `DA1A.22448F` — odometer
- `DA18.221940` — transmission/drive-unit fluid temp · `DA18.221B30` — gear
- `DA11.22153E` — oil temp · `DA11.22002F` — aux voltage/fuel-level
- `DA28.224A7A` — tire speed sensors · `DA28.224C2D` — steering angle
- `DB33.01xx` — standard J1979 (mostly EV placeholders; `0142` voltage real)

## Wake-and-read priority list (next live pass)

Car must be in **Ready** (ECU CB/1D/40 sleep fast when idle). Read in this order:
1. `18DACBF1` → `222B43` (SOC, byte0/255×100) and `2227C6` (SOC HD, u16/65535×100)
   — verify ~49% on our car
2. `18DACBF1` → `222AF5` (cell V avg/max/min, u16/10000 V)
3. `18DA1DF1` → `2233E5` (pack voltage — derive formula from the reading)
4. `18DA40F1` → `224368`–`22436C` (**pack current / charging** — the missing
   signal; read while charging so it's non-zero, derive formula, diff vs idle)
5. `18DA40F1` → `22434F` (HV battery temp — cross-check vs our `4127`/`40E5`)
6. `18DA40F1` → `224181`–`224240` sample (96 CMU cell voltages, multiframe) —
   read a few while pack is active
7. Re-confirm our `416C`/`4127`/`40E5` module V + temps

Everything here except our own ECU-40 findings is documented-but-**uncaptured**
in OBDb — reads become upstream contributions.
