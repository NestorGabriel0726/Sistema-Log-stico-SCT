# R3.6-E — Scoped Flutter client (simulation only)

Baseline 9478ce5, R3.6-D/F1 homologated. No new dependencies, migrations,
provider SDKs, OS permissions, production endpoint, credentials, native
service or deployed worker. Default adapter is unavailable on every
platform; platform classification covers Android, iOS, Web, Windows,
macOS; Linux/other unsupported. Only explicit test injection can simulate
permission and endpoint/proof arrival. No nonce derivation or public
simulation RPC. Actual native OS permissions, registration and background
delivery are gated by F, not claimed by E.

One controller per operational read lease (account/session/environment/
authority epoch). Explicit dialog before requesting permission, CAS status/
select/consent/begin/complete. Rotation preserves consent, verifies exact
revision, replaces proof only on server completion. Denied permission never
registers. Callback subscriptions fenced and cancelled; local opt-out
immediately fences adapter operations and clears secure context after
in-flight RPCs settle. Scope change invalidates results, does not reuse JWT.
On failed revocation, retire exact session with existing R3.6-B journal
and best-effort close, never reopen in same session. Storage failure cannot
guarantee persistence after process death; remote offline revocation not
instant. A stale generation cannot revoke newer generation/another tab.
No raw endpoint, nonce or notification content persisted/logged by client.

Foreground wakeups request authenticated R3.3 reconciliation only; no
mark-read, deep-link, local notification or business payload. Background
signals coalesced; resume rechecks permission and reconciles, no automatic
opt-in. Explicit user-started in-flight RPC can settle while backgrounded;
no new background rotation. A dedicated Web service worker narrow scope
is available only for explicit 127.0.0.1 simulation via Dart JS interop;
fixed MessageChannel request/response, same origin, no PushManager,
showNotification, push handler, data or Flutter root worker change.
Unregister after test wakeup. No browser runtime or native device claims
until tested. No service-worker registration in normal builds.

Tests: 10 unit + 2 widget; live SDK with fake endpoint uses existing CI-only
owner proof bridge, not application credentials. Mandatory R3.6-E SDK marker;
3 Node VM Web contract tests, 5 independent platform compile jobs with
debug/no-codesign native builds; no real platform credentials or deploy.
Local environment has Node but no Flutter/Dart/PG/Docker; local Web checks
possible, actual Flutter/SDK/build validation requires CI. No earlier
migration or permissions modified. Exact-HEAD gate: DB 62 migrations/
1124 pgTAP + D worker, Flutter expected 1413, Web tests/build matrix and
Realtime accumulated markers. Not homologated until all required tests pass.

Preventive review before branch publication: Node v22 executed all three Web VM contract tests successfully. Local Git blob hashes match staged JS files: bridge 30cb3f05566f12964080ba6d84363a2ae14e528f, SW 45c14d5fa97fbc4c4d6fe8a2898d268f48ce819d, tests c357ff2bd904ddfbc8b1a6a73cc5ee20183497f4. Actual Chromium navigation to the loopback test page was attempted, but blocked by environment policy (ERR_BLOCKED_BY_ADMINISTRATOR); no real browser execution claimed. Additional preventive review: cancelled adapter proof wait on opt-out, bounded wait for unsettled RPC, failed CAS never closes a newer generation, stale automatic rotation never revokes a newer tab's proof, explicit dialog context (Dart wildcard compatibility). No native push runtime tested. Platform build jobs are compilation gates only. No normal build activates the simulation adapter; test-only injection required.

Final review: the obsolete-context exception after retirement cannot enter automatic revocation; old-tab tests require zero remote clear and zero session retirement. Branch publication deferred until all staged changes and fixtures reviewed.

F1: Database 119 passed 62 migrations, 1124 pgTAP, Deno 7/7 and integrated worker; Realtime 76 passed all accumulated markers including E; Flutter 184 analyze-and-test passed 1413 tests and 3 Web contracts, 185 informational diagnostics. Web, Windows, macOS compiled; Android failed Gradle 9.1.0 below minimum, iOS failed missing AppIcon catalog. Checked Flutter 3.50.1 exact source DependencyVersionChecker.kt and gradle_utils.dart: minimum Gradle 9.3.1, AGP 9.1.1, KGP 2.4.10; template uses 9.5.0/9.3.1/2.4.20. Align all three to template, retain project memory tuning and flags, pin Flutter CI/Realtime to same tested SDK. Restore missing AppIcon and LaunchImage catalogs from exact Flutter 3.50.1 module template assets (default placeholder art; no new branding), verify PNG dimensions and source blob SHA before tree creation; explicit deployment target 15.0 matches SDK automatic upgrade. No business logic or previous migrations modified. All five builds remain mandatory; no bypass or reduced test gate. Native build execution requires CI; no real push or hosted Supabase changes.

F2: Database 120 passed 62 migrations, 1124 pgTAP, 56 R3.6-D assertions, Deno 7/7 plus live worker and 7/7 audit. Realtime 77 passed all accumulated SDK markers including E and exact ten-table publication. Flutter 185 passed all 1413 tests and three Web contracts (185 infos), Android/Web/Windows/macOS compiled. iOS catalog preflight passed both catalogs, then Xcode failed because Runner/Runner-Bridging-Header.h was absent. Audited every checked-in input in Flutter 3.50.1 template_manifest.json (39 non-README iOS paths) against the repository and checked PBXFileReference, build settings, Swift plugin registration and generated-file exclusions. The bridging header was the sole missing template input; restore exact SDK header importing GeneratedPluginRegistrant.h. Extend preflight to verify all 39 nonempty template inputs and the header reference, without committing generated plugin registrants or changing code signing. No business logic, prior migration, hosted environment, credential, native push capability or build gate changed. Native iOS build still requires CI confirmation.
