# BMW 330e: registering the under-bonnet (auxiliary) 12 V battery

**Status: research only, 2026-12-08. Nothing here has been sent to the car.
The read-only rule in `CLAUDE.md` stands; the routine below is a write and
falls under `docs/write-access-ideas.md` section 3.**

## Source

Published job documentation for the DME 8xx family, generated from BMW's
EDIABAS job file `dme8ff_r.prg` (revision 55.000) by the EdiabasX project:
`https://emdzej.github.io/ediabasx-docs-sgbd/sgbd/dme8ff_r/`. No BMW file is
in this repo, and none was run.

Why this file is probably the right family for our DME (address 12):

- Its identifiers match what the car answered: `409C`, `409D`, `409E`,
  `4021`, `4022`, `4023`, `402B`, `4083`, and routines `AE02`/`AE03`.
- `401F` on the car reads ASCII `R1C4I563E`, a Bosch MG1 / "DME 8.6" style
  software name.
- **Not confirmed:** the car's SGBD index (`22 F150`) reads `0F 24 27`
  (2026-12-08), but the published documentation lists no index values (its
  only scope note is "MDG1 DME8.x.x C-Muster"), so the index cannot be
  matched to this file. Revision 55 is also newer than a 2018 car's
  software. Every scale below that was fitted to the file's value ranges
  stays a guess until the file match is confirmed.

## BMW's names

- The under-bonnet battery is the **Zustartbatterie** / **ZSE-Batterie**
  (ZSE = Zustarteinrichtung, the "starter unit" in ISTA's English).
- Its charger is the **BCU** (Batterie Charge Unit, 150 W).
- The fault ISTA shows as "aged auxiliary battery" is
  `Zustartbatterie: Alterung erkannt`.

## What the job file says

| Job | Request | Note in the file |
|---|---|---|
| `ZSE_BATTERIE_TAUSCH` | `31 01 F3 02 A5` | registers a ZSE battery change. "Only B48 hybrid with SP15 (`BMW_IBS35UP_UP_SC == 1`)" |
| `ADAPTION_ZSE_BATTERIE_RESET` | `31 01 F3 01 A5` | resets the ZSE battery adaptions. Same SP15 note |
| `ZSE_BATTERIE_MESSWERTE` | `22 40C7` | ZSE battery SoC, SoH (overall and 8 partial), km at the last three replacements, histograms. Same SP15 note |
| `ZSE_MESSWERTE_IBS2015` | `22 40D9` | second battery sensor: Ah in/out, current, voltage, temperature, SoC |
| `UBATT_ZSEBATTERIE` / `IBATT_ZSEBATTERIE` | `22 5736` / `22 5732` | ZSE battery voltage (× 0.001 V) and current (× 0.02 − 200 A) |
| `SPANNUNG` (`BcuEcu_u`) | `22 5825` | BCU voltage (÷ 100 V) |
| `_STATUS_BCU` | `22 409C` | BCU actual V, target V, current, fault state, type. "`SY_HYBRID_GEN3`" |
| `DEGRADATIONZUSTART` | `22 4083` | start counter, km, SGR SoH factor, operating time. "HYB GEN20" |
| `LERNVARIANTE_BCU` | `31 .. F2 02` | BCU learned variant: clear / read |
| `STEUERN_BATTERIETAUSCH_REGISTRIEREN` | `31 01 F0 30` + selection bytes | the boot battery's registration (selection byte 2, bit 4) |
| `BZEDIAG_BATTERIETAUSCH` | `31 01 F3 00 A5` | the boot battery's registration, newer form |

The `A5` byte is the file's one-row table `T_1BYTE_TEXT_FUSI_A5_DOP` (165),
"value for the intended deletion of this adaption". The routine has start
only (no stop, no result request).

## What this explains in our captures

`409C` is the BCU, not a general "12 V at the battery" reading
(`docs/bmw-330e-sme.md` guessed the latter). Decoding the two reads with the
job's fields, layout inferred from the value ranges:

| Bytes | 11-08 | 11-15 | Reading |
|---|---|---|---|
| 0–1 | `05 96` | `05 96` | BCU actual 14.30 V |
| 2–3 | `00 8F` | `00 8F` | BCU target 14.3 V |
| 4–5 | `01 71` | `00 44` | BCU current 1476 mA / 272 mA (× 4 mA, inferred from the 262140 max) |
| 7 | `04` | `04` | type `0100` = "BCU with 150 W fitted" |

So the ~14.3 V level seen next to ~14.6 V is the under-bonnet battery's
charger, and the falling current fits a new battery filling up.

## The open problem

The registration routine and its read companion `40C7` are marked SP15 only
(BMW's 2015 electrical architecture, G-series). Our F30 is older, and the
two `4000–40FF` sweeps (11-08, 11-15) got **no answer on `40C5`, `40C7` or
`40D9`**. So `31 01 F3 02 A5` may simply be refused on this car, and ISTA's
"register auxiliary battery" for the F30 may do something else (an older job
file, or `F202`). The `5xxx` identifiers were never swept.

## In the app since signal set v03 (2026-12-08)

All service `0x22`, decoded from the 11-08 / 11-15 captures
(`test/bmw_dme_12v_v03_test.dart`):

- `409D`: BMW's field list matches the layout we had fitted, and names
  record bytes 13 / 18 as the HV SoC at start / end. All four top-ups are
  shown: odometer, days before the last park (`*_AGO`), days parked before
  it began (`*_WAIT`), 12 V SoC before and after. `*_AGO` uses the header's
  park clock, so it is "days ago" only when the car was parked recently.
  No live clock DID is in the job file, so there is still no calendar date.
- `402B`: a battery sensor, live: volts, amps (sign unchecked),
  temperature. The file names it the IBS; which battery it sits on is not
  checked. Its volts agree with J1979 `0142` within 20 mV, but only with
  the car on, when every 12 V reading is the DC/DC output, so the unit
  stays marked (`volts?`).
- `4022`: Ah in / out since registration, and the odometer at the last
  registration: word 18 = `1E59` = 77,690 km, as `bmw-330e-sme.md` guessed.
- `409C`: the under-bonnet battery's charger (voltage, target, current).

The signal format gained `fmt.sub` (one field minus another) for the two
day counts.

## Next step (reads only, allowed today)

Done 2026-12-08; results in "Read on the car, 2026-12-08" below.

Car in Ready. In the app: Scanner, header `6F1`, reply `612`, ext addr `12`,
ranges `40C5`-`40D9`, `5730`-`5737` and `F150`-`F150`. Or on the Pi:

    python3 sme_probe.py --target 12 --read F150 40C7 40D9 5736 5732 5825 409C 4083

- `F150` names the exact job file the DME wants. That settles which file to
  trust.
- If `40C7` answers, the SP15 jobs exist on this car, the SoH and
  last-replacement km of the under-bonnet battery become readable, and the
  routine is likely the right one.
- If `40C7` is refused but `5736`/`5732` answer, we at least get live
  voltage and current for that battery.
- Whatever answers can then go into the signal set. It was left out until
  then because a failing command is retried on every poll.

## If we ever send it

Per `write-access-ideas.md`: separate `actions` data, per-id allow-list,
one confirmation, before/after capture (`40C7`, `409C`, `4083`, fault
memory), off by default. Preconditions unknown (general registration guides
say ignition on, engine off). A refusal (`7F 31 xx`) changes
nothing; a positive reply resets the car's ageing model for that battery,
which is only correct because the battery really is new.

## Read on the car, 2026-12-08 (Ready, 12 V system at 14.7–14.8 V)

Full log on the Pi: `~/bmw-sme-probe/bmw_sme_20261208_*.txt` (holds the VIN).

| Request | Reply | Decoded with the job file |
|---|---|---|
| `22 F150` | `0F 24 27` | SGBD index. The published file lists no index values, so it cannot be matched |
| `22 40C7`, `40D9`, `5825` | NRC `0x31` | requestOutOfRange: absent in the default session (they may be absent, or readable only in another session) |
| `22 5736` | `39 73` | front battery voltage at its own sensor: **14.707 V** |
| `22 5732` | `27 0C` | front battery current: 9996 × 0.02 − 200 = **−0.08 A** |
| `22 5737` | `00 00` | engine-speed deviation (`dnmotdte`), unrelated |
| `22 409C` | `05 BE 00 93 00 0B 00 04 ..` | charger 14.70 V actual, 14.7 V target, 11 × 4 = 44 mA, type 150 W |
| `22 4083` | `00 00 C0 93 00 01 2F FA 64 3F 0F 25 78` | start counter 49,299 (49,195 on 11-08), 77,818 km, SGR SoH factor 1.00, operating time 10,579,572 s |
| `22 40D8` | 23 bytes | misfire-detection adaptions (3 counters + 10 words = 23 bytes, as the file says), unrelated |

What this settles:

- **The front battery does have its own sensor.** `5736` / `5732` are named
  "measured by the ZSE battery sensor" and track the charger's voltage. The
  earlier guess that the car sees it only through the charger was wrong.
- **The job file fits this DME** beyond the 12 V section: `40D8` has exactly
  the length its table gives. That is a fit, not a match: the SGBD index
  could not be checked against the file (see Source).
- **The SP15 block is absent**, so `31 01 F3 02 A5` will most likely be
  refused. That is still an inference: only sending it would show, and the
  read-only rule stands.
- Still unread: anything that states this battery's health or last
  registration. The fault `Zustartbatterie: Alterung erkannt` shows the DME
  judges its age, so a store exists somewhere.

`5736` / `5732` are in signal set v03 as `AUXBAT_VOLTAGE` / `AUXBAT_CURRENT`.

## Reads-only hunt for the front battery's health (2026-12-08)

Corrections to `bmw-330e-sme.md` from the job file:

- `40E6` / `40E7` / `40E8` are the three electric water pumps (turbo,
  charge air, EME): supply voltage ÷ 10, current, temperature − 50, speed.
  They are not 12 V battery records; the "14.5 V" is the pump supply.
- `40B5` is the battery ageing record (`BZEDIAG_SOH`), 22 bytes as the file
  says. Overall SoH and its quality read −1 on 11-08 and 11-15 (not worked
  out yet after the boot battery's registration). In v03 as `LVBAT_SOH`,
  shown once the car sets it.

Candidates never read on this car, from the file's `0x22` table:

| DID | Name in the file | Scale |
|---|---|---|
| `59AA`, `59AB` | health in %, and its quality (`SwSABMW_ValSoh`) | s8 |
| `59A2` | odometer when the current battery was fitted | u16 × 10 km |
| `59A3` | day of the last battery change | u16 |
| `59A1` | charge balance in − out | s32 × 0.01 Ah |
| `59A4`, `59A5` | capacity available at full charge, and its quality | u8 Ah |
| `59A7`, `59A8`, `59AC`, `59AD` | terminal voltage, temperature, SoC, SoC quality | × 0.001 V; − 126 |
| `5916` | relative SoC of the low-voltage battery | u8 × 0.5 % |
| `460E` | distance to the start-capability limit | u16 × 0.004 − 100 % |
| `5989`, `5636` | end reason of the cyclic top-up; emergency top-up stop status | u8 |
| `4733`–`4735` | charger (BCU) message-monitoring error status | u8, u32, u32 |
| `6277`, `6477` | BCU target voltage: tester value, output value | u16 × 0.1 V |
| `40A5`, `40B6`, `40BE`, `40DF` | start-capability history and limits, ageing-detection history, HV top-up history | tables |

The file does not say which battery `59A1`–`59AD` describe. The test: a
front-battery value should sit near `5736` (voltage) or show a fitting
odometer other than 77,690 km.

    python3 sme_probe.py --target 12 --read 59AA 59AB 59A2 59A3 59A1 59A4 59A5 59A7 59A8 59AC 59AD 5916 460E 5989 5636 4733 4734 4735 6277 6477 40A5 40B6 40BE 40DF 5736 402B

Second lead, also a read: the DME's fault memory (service `0x19`). The
front-battery faults are `0x218217` (charge unit: secondary battery
defective), `0x218218` (Zustart battery defective) and `0x218219` (Zustart
battery: ageing detected). If none is stored, the car is not complaining
about the unregistered battery.

### Result of the shortlist read (2026-12-08, car on)

| DIDs | Reply |
|---|---|
| `59AA` `59AB` `59A2` `59A3` `59A1` `59A4` `59A5` `59A7` `59A8` `59AC` `59AD` | NRC `0x31` |
| `5636` `40A5` `40B6` `40BE` `40DF` | NRC `0x31` |
| `5916` | `BD`, later `BE` (× 0.5 % = 94.5 / 95 %, if the file's scale applies) |
| `460E` | `9D 01`, later `9D 82` |
| `5989`, `4733` | `00` |
| `4734`, `4735` | `00 00 00 00` |
| `6277`, `6477` | `00 00` |
| `5736` | `39 73` → `39 75` (14.707 → 14.709 V) |
| `402B` | `00 5A 89 0C 09 B1 ..`, later `00 5A 89 18 09 B3 ..` |

None of the health, fitted-at or capacity values answered. NRC `0x31`
(requestOutOfRange) is also what UDS returns for an identifier that exists
only in another diagnostic session, so "absent" is not proven; switching
session (`10 03`) is outside the read-only rule and was not tried. Together
with the unmatched SGBD index, this is also consistent with `dme8ff_r`
not being this DME's exact file.

## DME fault memory, 2026-12-08 (car on, 12 V at 14.9 V)

Read through the Pi with a one-off script (`19 02` only; log
`~/bmw-sme-probe/bmw_dtc_*.txt`, no VIN), then again with
`sme_probe.py --target 12 --dtc` (same result for mask `0C`).

| Request | Result |
|---|---|
| `19 02 0C` (pending or confirmed; BMW's own mask) | 0 codes |
| `19 02 2D` (failing, pending, confirmed, or failed since the last clear) | 3 codes, none for the front battery |
| `19 02 FF` | 289 codes reportable; the Viecar's buffer cut the reply after 38 (full list 1,159 bytes) |

The three "failed since the last clear" codes, named from the job file:

| Code | Status | Text in the file |
|---|---|---|
| `21A117` | `0x20` | limp-home manager: request to switch the combustion engine on, from the electric-machine control unit |
| `21B01C` | `0x20` | fuel filler flap sensor, signal implausible: stuck open |
| `12B304` | `0x60` | post-catalyst lambda sensor heater, control: open circuit |

**Conclusion.** `218217`, `218218` and `218219` are neither stored nor in
the failed-since-clear set, about a month after the unregistered front
battery went in. The DME is not complaining about it, so registration is
not needed for now. Caveat: a fault memory clear resets this evidence, and
the ageing test may simply not have run yet. Re-read `19 02 2D` after a few
more weeks; the registration routine stays unsent.

`--dtc-mask FF` in `sme_probe.py` hits the same adapter limit; use `0C` and
`2D`.
