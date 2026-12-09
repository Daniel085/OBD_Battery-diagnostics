# Team review — 2026-12-01

Seven reviewers from the agent roster in `.claude/agents/` evaluated
the app as it stood on branch `lyriq-signal-fixes` (PR #10, at `8b5b693`). All were read-only.
Only QA ran tests; the others reviewed from the source. Line numbers refer to that commit.

| Reviewer | Verdict |
|---|---|
| security-reviewer | **Block**: two high findings confirmed (terminal can send any service; full Lyriq VIN public) |
| architect | **Reject as it stands** (no read-only allow-list); approve with changes once it lands |
| product-manager | Contributor tooling strong; the owner-facing report breaks the "confirmed vs hypothesis" rule |
| qa-engineer | `flutter analyze` clean, `flutter test` 268/268; 5 faults reproduced with probe tests |
| ux | Lost connection invisible outside Home; report "OK" with no data; weak connect feedback |
| first-use-reviewer | Biggest obstacle: the dashboard never shows the connection state |
| designer | Four verdict palettes, light mode fails AA contrast, spread verdict is colour-only |

Findings raised by more than one reviewer are marked with the reviewers in brackets.

## Blockers (before the next TestFlight)

### B1. The full Lyriq VIN is in the public repo [security; confirmed]
- The serial after `1GYKPTRL5SZ` is unmasked in `signalsets/Cadillac-Lyriq-2025/v01.json:6`,
  `v02.json:6`, `v03.json:6`, `docs/lyriq-re-log.md:3`, `docs/lyriq-dashboard.html:122` and
  `docs/garage-dashboard.html:130`.
- It is on `origin/main` (repo is public) and in history since `954d8f6`. The signal sets are
  bundled assets (`pubspec.yaml:44-46`), so every TestFlight build carries it.
- The BMW VIN is masked everywhere, including hex and multi-frame forms.
- **Fix:** mask the last 6 characters in all six files and bump the signal-set provenance.
  Masking does not remove it from history; that needs a history rewrite and a force-push.

### B2. Nothing enforces the read-only rule [security, architect; confirmed]
- **Terminal:** typed text goes straight to `source.send` (`lib/ui/terminal_screen.dart:52-62`,
  `201-226`). `04` (clear DTCs), `14FFFFFF`, `1101` (ECU reset), `2E…`, `31…`, `27…`, `ATPP…`
  and `ATWS` all reach the adapter. It is reachable from Home (`home_screen.dart:61`) and the
  dashboard (`dashboard_screen.dart:64`). `ElmBleSource.send` re-sends once after a timeout
  (`elm_ble_source.dart:391-402`), so such a command can go out twice.
- **Signal sets:** `Command.fromJson` accepts any service byte (`lib/engine/signal_set.dart:96-117`);
  the schema has no enum for `cmd`. `hdr`, `rax` and `eax` are pasted unchecked into
  `ATSH`/`ATCRA`/`ATCEA` (`lib/transport/elm327_protocol.dart:28-31`, `73-79`), so a `\r` injects
  a second command. `tools/obdb-import/import_obdb.py:185` copies `cmd` through as-is. Only the
  Ford sets are tested for `22`-only (`test/obdb_import_test.dart:90`).
- All shipped sets use only `22` and `01` today (checked by script), so this is latent outside
  the terminal.
- `lib/protocol/uds.dart:9-10` calls `0x10` DiagnosticSessionControl "modelled".
- **Fix:** one `ReadOnlyGuard` `DataSource` decorator applied where `activeSource` is built
  (`_recorded()`), so the poll loop, drive mode, terminal, scanner and signal check all pass
  through it. Allow AT commands except `PP`, `WS`, `BRD`, `BRT`, `SD`, and hex requests starting
  `22`, `19`, `01`. Reject other services in `Command.fromJson`; validate `hdr`/`rax`
  (`^[0-9A-F]{3}$|^[0-9A-F]{8}$`) and `eax` (`^[0-9A-F]{2}$`), and the same scanner fields; add
  a schema enum and a test over every bundled set.

### B3. The report says "Overall: OK" when nothing was assessed [PM, UX, first-use; confirmed]
- `overallSeverity` starts at `ok` (`lib/engine/battery_health.dart:139-145`), and "No battery
  health concerns detected" is added whenever there is any reading (`:377-380`).
- The Lyriq v03 set has no SOH, no SOC and no cell voltage or temperature triples, so no
  grading rule runs and the report is green. The report can also be opened before any reading
  arrives (`report_screen.dart:71-82`), with no "as of" time.
- `docs/ship-readiness.md` asks for "descriptive, never verdictive" and a disclaimer on first
  export; there is no disclaimer in `lib/`.
- **Fix:** an "Insufficient data / Not assessed" result, a list of checks that ran and did not,
  the read time, and export disabled with no readings.

## Confirmed bugs

| # | Bug | Where | Found by | Size |
|---|---|---|---|---|
| 1 | Leaving and re-entering Drive while a read is in flight starts extra drive loops (probe: 19 → 77 reads/s after three toggles). | `app_controller.dart:476,504,608`; `drive_screen.dart:41,52` | QA (reproduced) | S |
| 2 | A reply from the wrong ECU is decoded as the requested one; the CAN id is parsed but never checked against `rax`. With two ECUs answering, the last frame wins. | `elm327_protocol.dart:198`; `diagnostics_client.dart:128-131` | QA (reproduced) | S |
| 3 | Invalid ext-address in the DID scanner leaves polling paused for the session: `holdAdapter()` runs before an `int.parse` outside the `try`. | `scanner_screen.dart:111-138` | architect, UX, security | S |
| 4 | A demo-mode capacity test persists and later lands in the real car's SoH history and report. | `app_controller.dart:244-252,380,691,992-997`; `main.dart:39` | first-use | S–M |
| 5 | Link loss is shown only on Home; Dashboard, Drive and Capacity keep the last values as if live; a drop before the first reply leaves "Waiting for first readings…" spinning. | `home_screen.dart:125`; `dashboard_screen.dart:134,857-883`; `capacity_screen.dart:199` | UX, first-use | M |
| 6 | Drive mode falls back to the Lyriq's 352.1 V for every vehicle; the temperature fallback reads Lyriq-only ids (`HVBAT_TEMP_3`, `HVBAT_TEMP_MAIN`, the latter not in v03). | `app_controller.dart:434,577-579,625` | architect | S |
| 7 | `fmt.map` rounds before lookup (`labelFor(0.4)` → "OK"); latent. | `formula.dart:83` | QA (reproduced) | S |
| 8 | A negative reply for another service (`7F 19 31` to a `22` request) counts as this command rejected. | `uds.dart:89` | QA (reproduced) | S |
| 9 | One malformed single frame throws `RangeError` and aborts a whole DID sweep. | `isotp.dart:68` | security | S |
| 10 | `le` whole-byte check is an `assert`, stripped in release builds. | `formula.dart:55` | architect | S |

Items 5 and 6 bear on PR #10 itself.

## Claims beyond the evidence

- **Grading ignores the `?` mark.** SOH, cell imbalance and temperature spread are graded
  whatever the unit says (`battery_health.dart:331-375`); only module defects check `?`. On the
  Ford hybrid `HVBAT_SOH` and `HVBAT_CELLTEMP_*` are guesses and could print CRITICAL. The same
  value feeds the dashboard "reported by vehicle" tile (`dashboard_screen.dart:604-609`) and the
  SoH history (`app_controller.dart:233-240`). [PM]
- **BMW SOH shown as confirmed.** `signalsets/BMW-330e-2018/v02.json:131` says "NO ground truth
  yet" but `:140` uses `percent` with no `?`; the vehicle picker says "SOH … confirmed
  on-vehicle" (`signal_set_repository.dart:25-27`). [PM, first-use]
- **Onboarding promises "module voltages"** (`onboarding_screen.dart:29`) and state of health
  (`:31`) that the Lyriq cannot give without an hours-long capacity test. [PM, first-use]
- **Lightning current** is shown unmarked though OBDb records no sign convention. [PM]
- **Measured SOH precision:** shown as "94.0 %" (`capacity_screen.dart:212-218`,
  `dashboard_screen.dart:599`) and to 3 decimals in the report, with no range for whole-percent
  dash SOC entries (`capacity_test.dart:255-261`). [PM]
- **Demo output is never labelled:** `isDemo` is unused in `lib/ui`; the PDF and CSV/JSON
  shares look identical to a real session. [first-use]
- **Shared captures are not cleaned of the VIN:** no masking in `RecordingSource`, the sweep
  writer or the captures share; the Lyriq "discover ECUs" scanner preset sweeps `F190`–`F19F`
  (`scanner_screen.dart:229-230`). [PM, security]

## Report and PDF

- Metrics show raw keys and 3 decimals (`battery_health.dart:111-136`; `report_screen.dart:94-98`;
  `report_pdf.dart:66-74`). [PM, designer]
- The PDF readings table prints unit names (`fahrenheit`, `celsius?`) because it calls
  `unitFor`, not `symbolFor` (`report_pdf.dart:92-93`).
- No embedded font: Helvetica probably cannot draw `→` and `−` in Lyriq v03 signal names
  (`v03.json:320,366`). Inferred, not seen.
- Fixed A4, UTC ISO timestamp, no page footer; the report shows the id slug, not the vehicle
  name (`app_controller.dart:999`); the capacity test contributes three bare numbers with no
  date, SOC range or ± (`app_controller.dart:992-997`).
- **Fix:** plain-language labels and units, test conditions, confirmed and unconfirmed in
  separate sections, embedded TTF, Letter in the US, local time, page footer.

## Screens and flows

- **Connect:** no progress during connect/init (BMW setup is slow); rows stay tappable so a
  second tap starts a second connect; rows are silently disabled until a vehicle is picked, so
  "Select a vehicle first" never shows; no scan timeout or "nothing found" state; unnamed
  devices hidden; the vehicle choice is not remembered. (`home_screen.dart:108-193`,
  `app_controller.dart:767,792-859`) [UX, first-use]
- **Locked phone:** no lifecycle observer; the session and recording stop silently; Android has
  no keep-awake (`keep_awake.dart:15`). [first-use, UX]
- **Navigation:** Back from the dashboard leaves the connection polling with no way back except
  reconnecting; the capacity test and SoH history need a connection to open. [UX]
- **Drive recording:** leaving Drive stops drive mode but the bar still says "Recording"; no
  warning that locking the phone stops it. Endless spinner if no samples arrive
  (`drive_screen.dart:84`); "unsupported" copy names only the Lyriq (`:77`). [UX, first-use]
- **DID scanner:** no Stop button; the sweep keeps holding the adapter after the screen closes;
  the dashboard freezes with no "paused by a tool" notice. [UX]
- **Captures:** delete has no confirmation (`captures_screen.dart:138-145`); files beyond 60
  are pruned silently (`capture_store.dart:23`). [UX]
- **Capacity:** SOC fields accept >100 or garbage (`capacity_screen.dart:285-307`); status says
  "Waiting for charge current" while disconnected. [UX]
- **Smaller:** "N signal(s) unavailable" does not say which; refused Bluetooth permission has no
  link to Settings; a failed demo start says only "Connect failed." [UX, first-use]

## Visual system and accessibility

- **One verdict palette:** four exist for one idea (`battery_visuals.dart:229-231`,
  `dashboard_screen.dart:462-464`, `drive_screen.dart:207-209`, `report_screen.dart:22-33`,
  `report_pdf.dart:13-24`), with two vocabularies (good/watch/check vs ok/info/warning/critical).
  Add a `ThemeExtension<StatusColors>` per brightness tuned to 4.5:1. [designer]
- **Contrast (light mode, computed):** amber chip text 1.38:1, green 2.21, "Discharging" 1.95,
  "Charging"/"REGEN" 2.52, "POWER" 2.87; report banner white on orange800 3.08, on green700 4.12
  (both fail for 14 px bold). Dark mode mostly passes. [designer, UX]
- **Colour-only meaning:** the spread chip has no verdict word (`battery_visuals.dart:251`);
  report warnings show severity as a 12 px dot (`report_screen.dart:102-103`). Add the word
  and an icon. [designer, UX]
- **Screen readers:** no `Semantics` anywhere in `lib/ui`; the SoH chart, power graph, power bar
  and spread tracks have no text alternative. [UX]
- **Text scaling:** `FittedBox` in `_ReadingCard` and `_kv` undoes larger system text; the Home
  "2. Connect adapter" row and the three-tile health row likely overflow at 320 pt / 200 %. [UX]
- **Unconfirmed values:** five different marks, all faint; no `?` legend on the dashboard (only
  Drive has one, `drive_screen.dart:385`); `_withUnit` drops the `?` for `fmt.map` names
  (`dashboard_screen.dart:894`). Use one "unconfirmed" badge everywhere. [designer, UX, first-use]
- **Drive screen:** the power-bar scale grows silently with no end labels; the graph has no
  y-axis values; stale dials are shown only by opacity 0.4; `fontFamily: 'monospace'` is
  probably not registered on iOS; use tabular figures. [designer]
- **SoH chart:** primary/secondary series are both teal; the unverified BMS index looks like the
  measured line; draw unverified series dashed. [designer]
- **Literals:** 36 colour, font-size and font-family literals in `lib/ui`; the metric text
  style is rebuilt inline; the `_ComputedRow` note uses `cs.outline` (~4.07:1). [designer]

## Architecture

- **`AppController` (1050 lines, ~9 jobs):** split into `ConnectionService`, `AdapterBus`
  (poll, drive loop, adapter lease) and feature controllers, with `AppController` as a facade
  for one release. Do the adapter lease first. [architect]
- **Adapter exclusion is a convention:** flags with 10 ms busy-waits
  (`app_controller.dart:726-740`); holds are counted, so two tools can interleave; `activeSource`
  is public (`:715`) and the terminal and scanner use it outside `withAdapter`. Use an async
  mutex lease and hand out the source only inside it. [architect]
- **Layer cycle:** engine imports transport (`diagnostics_client.dart:13-14`) and transport
  imports engine (`bmw_cardata_source.dart:17-18`). Move `DataSource` and `elm327_protocol.dart`
  under `lib/protocol`. `UdsTransport`, `UdsDiagnosticsClient`, `DoipSource` and
  `BmwCarDataSource` are not wired into the app; `ElmUdsTransport` is documented but does not
  exist (`uds_transport.dart:5`). Converge or mark them parked. [architect]
- **Vehicle catalogue in code:** `SignalSetRepository.catalogue` (`signal_set_repository.dart:23-46`)
  hard-codes ids, pinned versions and "confirmed" notes; `home_screen.dart:25` picks the
  simulator by `startsWith('Cadillac')`. Use a `signalsets/index.json` manifest. [architect]
- **Signal-set contract is loose:** no `additionalProperties: false` (a typo like `nulmin` is
  ignored); 12 ad-hoc `_xxx` keys in Lyriq v03; no test validates bundled sets against the
  schema; the `?` mark is re-parsed with `endsWith('?')` in 6+ places; no registry of canonical
  ids with unit and sign semantics. Write `docs/signal-contract.md`. [architect]
- **Contributor path:** no generic J1979 vehicle for an unsupported car; the DID scanner opens
  only after connecting and defaults to BMW addresses; correlation and draft-signal steps have
  no screen; adding a vehicle needs Dart and `pubspec.yaml` edits; there is no
  `CONTRIBUTING.md`, and the VIN-masking rule is not written down in the repo. [first-use]
- **DoIP (not wired in; fix before it is):** `decodeOne` trusts a 32-bit length
  (`doip.dart:96`); a bad header corrupts `_rx` for every later read; replies from any source
  are accepted when the target is the gateway (`doip_source.dart:178`). [security]

## Tests

QA ran `flutter analyze` (clean) and `flutter test` (268 passed, 0 failed, 0 skipped, ~9 s).
Probe tests ran in a separate package outside the repo.

**Verified working by probe:** all 11,514 replies in the five Lyriq session captures decode
through v03 with no Format or Range errors and no value outside min/max (only 58 NO DATA);
truncated multi-frame, pending-only `7F 22 78`, `<RX ERROR`, short single frames and a
`SEARCHING...` line are handled; addressing is re-sent after `withAdapter` in drive mode; BMW
`freq` values are merged, not replaced.

**Recommended, ranked by the faults they would catch:**
1. Check the CAN id against `rax` in `read()`, with a two-ECU replay test. S
2. Single-instance drive loop (generation counter), with a stop/start-mid-read test. S
3. Replay every session capture (Lyriq and BMW) through the current signal set: no
   Range/Format errors, values within min/max. S–M
4. Inject a clock (`package:clock`) and move controller tests to `fakeAsync`; make `_until`
   fail on timeout (`test/link_drop_test.dart:58`). M
5. Fix the "normal polling should resume" assertion, which cannot fail
   (`test/drive_mode_test.dart:73-75`). S
6. Extract the BLE prompt assembler (`elm_ble_source.dart:341-360`) into a pure class and test
   chunk splits and stale replies. M
7. Make `ReplaySource` keyed by (header, request) so an un-restored header fails a test. M
8. Exact-match `labelFor`; service check in `parseResponse`; a test each. S
9. Report screen and PDF widget tests under °F and miles. S

**Flaky-timing risks** (passed this run): wall-clock sleeps with count thresholds in
`drive_mode_test.dart:59,123,166`, `poll_reentrancy_test.dart:70,110`,
`session_capture_test.dart:193`, `drive_recording_e2e_test.dart:24`.

## Documentation drift

- README: "54 tests" (there are 268 in 37 files); the SME "does not respond over the standard
  OBD port"; Lyriq pack voltage "confirmed" (v03 says `2429` is not voltage); demo button name;
  v01 links.
- `CLAUDE.md`: "18 test files".
- `docs/on-vehicle-validation.md`: BMW section points at v01 offsets; Lyriq section says the
  HV-BMS DIDs are unknown.
- `docs/ship-readiness.md`: lists the app icon, privacy policy and settings screen as open;
  all three exist.
- `docs/reverse-engineering.md:33-42`: says an OBDLink is "strongly recommended" (README and
  onboarding say a clone is enough) and points at Lyriq v02.

## Keep as is

- The read-only promise stated plainly in onboarding.
- Measured, reported and BMS-index health figures never merged; a BMS index of 0 shows as "—".
- Cell spread not graded under load, for mixed sensors, or for unconfirmed units.
- Equivalent full cycles labelled as computed by the app.
- The capacity test's error model and sampling coverage; it survives restarts and is not
  offered without `pack` facts.
- The `?` mark carried through unit conversion (°C? → °F?).
- Phone-side session recording, the signal check (with Stop, saved even if the screen closes),
  the quick-note button, the captures screen, and demo mode.
- No telemetry (`PRIVACY.md`).
- Pi scripts send only `22`/`01` plus AT setup, run unprivileged, and contain no secrets.

## Status — 2026-12-08

What changed after this review. "Fixed" means in code with offline tests;
none of it has run on a real adapter or car yet.

**Blockers**
- B1 (Lyriq VIN): masked in all files (PR #11, in TestFlight build 7). Still
  in git history from `954d8f6` and in builds up to 6; removing it needs a
  history rewrite and a force-push of the public repo, not done.
- B2 (read-only rule): enforced per command line. `ReadOnlyGuard` wraps
  every source; AT commands are an allow-list, headers must be diagnostic
  ids, requests must be service `22`/`19`/`01`; the signal-set loader and
  schema reject anything else; the scanner validates its fields. The
  security reviewer sent the first version back (deny list) and approved
  the second at `c3addb9`, after replaying 12,329 captured replies and all
  8 bundled sets through it with no refusal and no changed decode.
- B3 (report "OK" with nothing assessed): fixed. Overall result can be
  "Not assessed"; each check says whether it ran and why not; unconfirmed
  (`?`) values are shown but not graded; the report carries the read time and
  cannot be exported with no readings.

**Confirmed bugs:** 1 (extra drive loops), 2 (wrong-ECU reply), 3 (scanner
left polling paused), 4 (demo capacity test persisted), 5 and 6 (remaining
parts), 7, 8, 9 and 10 are fixed, each with a test that failed before.

**Tests:** recommendations 1, 2, 5 and 8 done; fixed sleeps replaced by
waits that fail on timeout in the five files listed under "Flaky-timing
risks". CI (GitHub Actions) now runs analyze and the suite on every PR.

**Documentation drift:** all five items fixed.

**Still open**
- Security, from the re-review of the guard: `ATCAF1` is not in the init
  sequence (an adapter whose stored default is formatting off would frame
  requests differently); after a timeout the BLE source sends the next
  command without waiting for a prompt (`elm_ble_source.dart`). Both change
  what a real adapter is sent or how replies are matched, so they wait for
  a session with the adapter (`ATPPS` in the terminal shows the stored
  defaults without a car). The terminal can still leave the adapter in a
  state the poll loop does not repair (`ATH0`, or the wrong `ATSP`): reads
  then fail until reconnect; availability only. `6xx`/`7xx` headers include
  normal-traffic ids on cars without a gateway: accepted residual.
- Claims beyond the evidence: the dashboard tile and SoH history still take
  an unconfirmed `HVBAT_SOH` as read; BMW SOH has no `?` though it has no
  ground truth; the Ford Lightning set has SOH and cell temperatures without
  `?` though we never read that truck (fix in the import map); onboarding
  copy; measured-SOH precision; demo output is not labelled in exports;
  shared captures are not cleaned of the VIN.
- Capacity test: one saved slot is shared by all vehicles (tests now carry
  their vehicle id, so this can be fixed); results saved before 2026-12-08
  have no vehicle id and are still used as before. Demo drive recordings are
  still saved.
- No disclaimer on first report export.
- Everything under "Report and PDF", "Screens and flows", "Visual system and
  accessibility" and "Architecture" not named above; test recommendations 3,
  4, 6, 7 and 9.

## Not reviewed

- Real BLE behaviour (Nordic-UART auto-detection), iOS permission timing, keep-awake on a device,
  the rendered PDF, actual `fromSeed` tones, tablets, Android flows, localisation.
- `contrib/` content (included in the VIN scan only), the drift database and stores beyond
  `capture_store`, the correlation internals, a history scan for secrets other than VINs.
