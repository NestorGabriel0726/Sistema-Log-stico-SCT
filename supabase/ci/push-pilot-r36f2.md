# R3.6-F2 — Executable Firebase compatibility probe (candidate)
Baseline: f689932 / functional baseline 18df06c. F1 plan approved.
This is not a Firebase implementation. No real config, credentials, project,
provider invocation, hosted Supabase operation, migration or F3 work.

Candidates pinned in disposable export only: firebase_core 5.2.0,
firebase_messaging 17.1.0, Flutter 3.50.1. Root pubspec and lock unchanged.
Exact FID signatures in current 17.1.0 Dart reference: register/unregister
Future<void>, onRegistered/onUnregistered Stream<String>; compile-only
tear-offs, never executed. No SDK initialization, permission request or
Supabase auth in standalone probe. Source templates use .dart.in so normal
Flutter analyzer/build does not import uninstalled candidates.
Android export uses separate application ID, minSdk >=24, removes production
deep links, FCM auto-init false, analytics disabled/deactivated, FID flag
true, removes FirebaseInitProvider, INTERNET/POST_NOTIFICATIONS/C2DM RECEIVE
permissions; no google-services plugin/config, no live service endpoints.
Verify actual packaged manifests in debug and release, R8 mapping required.
No APK upload/installation/launch; not a runnable pilot app. Production
five platform gates remain unchanged; SDK candidates tested on Android only.

Preflight: isolated sct/r36f2-preflight ref first, no integration branch
promotion until resolved lock and gates approved. Existing package stanzas
(including version/hash) must be identical; reject conflicts rather than
silently update Supabase or other packages. On preflight, emit exact
lockfile lines and Git blob hash; review and commit lock before integration
branch promotion; enforce lockfile in subsequent runs. No fabricated lock.
No secrets used by probe; read-only checkout and no real Firebase call.
Local authoring environment lacks Flutter/Dart/Android SDK and DNS access
to pub.dev; actual resolution and native builds must run in CI.
Sources checked 2026-12-04:
https://pub.dev/packages/firebase_core/versions/5.2.0
https://pub.dev/packages/firebase_messaging/versions/17.1.0
https://pub.dev/documentation/firebase_messaging/latest/firebase_messaging/FirebaseMessaging-class.html
https://firebase.google.com/docs/cloud-messaging/flutter/get-started
https://supabase.com/changelog.md
Do not initiate F3 before approval of full gate.

Preventive review additions: four stdlib tests for manifest flags, packaged permission/ID checks, exact lock preservation and checkout guard; run before SDK resolution. Preflight branch also runs the unchanged normal SCT 1413 tests, three Web tests and all five builds, with exact Flutter 3.50.1. Probe refuses nested worktrees; no Firebase SDK imports in normal app. Candidate lock checksum rechecked after both builds. Current baseline uses Supabase CLI 3.2.0 already pinned; no upgrade/downgrade. F1 Database 122 passed 62 migrations, 1124 pgTAP, Deno and worker; Realtime 79 passed E and accumulated gates; Flutter 187 analyze/test 1413 passed, full matrix initially pending.
