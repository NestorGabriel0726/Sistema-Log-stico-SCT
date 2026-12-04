import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/app/app.dart';
import 'package:transport_logistics/app/operational_ui_boundary.dart';
import 'package:transport_logistics/app/router.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/core/widgets/receipt_view_modal.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/operational_read_context.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/repositories/supabase_receipts_repository.dart';

class _NoNetworkClient extends Fake implements SupabaseClient {}

class _Harness {
  final client = _NoNetworkClient();
  final owner = Object();
  int generation = 1;
  OperationalAuthorityEpoch? authority;
  String user = 'user-a';
  String environment = 'environment-a';
  String session = 'session-a';
  int continued = 0;
  final delayed = Completer<void>();
  late final selection = StateProvider<OperationalReadScope?>((_) => scope());
  late final container = ProviderContainer(overrides: [
    backendModeProvider.overrideWithValue(BackendMode.supabase),
    supabaseClientProvider.overrideWithValue(client),
    operationalReadScopeProvider.overrideWith((ref) => ref.watch(selection)),
    routerProvider.overrideWith((ref) {
      ref.watch(operationalUiEpochProvider);
      final router = GoRouter(
        navigatorKey: GlobalKey<NavigatorState>(),
        routes: [GoRoute(path: '/', builder: (_, __) => _Home(this))],
      );
      ref.onDispose(router.dispose);
      return router;
    }),
  ]);

  OperationalReadScope scope() {
    final g = generation;
    final u = user;
    final e = environment;
    final s = session;
    return OperationalReadScope(client: client, owner: owner,
      environmentId: e, userId: u, stamp: (u,s), generation: g, authority: authority,
      isCurrent: () => generation == g && user == u &&
          environment == e && session == s);
  }

  void publish() => container.read(selection.notifier).state = scope();

  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container, child: const TransportApp()));
    await tester.pumpAndSettle();
  }

  Future<void> stop(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    container.dispose();
  }
}

class _Home extends StatelessWidget {
  const _Home(this.h);
  final _Harness h;
  @override
  Widget build(BuildContext context) => Scaffold(body: Column(children: [
    const Text('Painel seguro'),
    TextButton(onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: TextField(key: Key('draft'))),
    )), child: const Text('Formulário')),
    TextButton(onPressed: () async {
      final approved = await confirmDialog(context, 'Confirmação antiga');
      if (approved) h.continued++;
    }, child: const Text('Diálogo')),
    TextButton(onPressed: () async {
      await h.delayed.future;
      if (!context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
      h.continued++;
      await showStoreMessage(context, 'Resposta antiga');
    }, child: const Text('Operação pendente')),
    TextButton(onPressed: () => ReceiptViewModal.show(
      context: context, path: 'old.pdf', fileName: 'comprovante-antigo.pdf',
      bytes: Uint8List.fromList([1,2,3]),
    ), child: const Text('Comprovante')),
  ]));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('R2.6 same-session permission revocation closes receipt and prevents pending continuation', (tester) async {
    final h = _Harness();
    final old = h.authority = OperationalAuthorityEpoch('grant');
    await h.start(tester);
    await tester.tap(find.text('Operação pendente'));
    await tester.tap(find.text('Comprovante'));
    await tester.pumpAndSettle();
    expect(find.byType(ReceiptViewModal), findsOneWidget);
    old.invalidate();
    h.authority = OperationalAuthorityEpoch('denied');
    h.delayed.complete();
    h.publish();
    await tester.pumpAndSettle();
    expect(find.byType(ReceiptViewModal, skipOffstage: false), findsNothing);
    expect(find.text('Resposta antiga'), findsNothing);
    expect(h.continued, 0);
    expect(h.generation, 1);
    await h.stop(tester);
  });

  testWidgets('R2.2-E environment change destroys imperative draft and dialog', (tester) async {
    final h = _Harness();
    await h.start(tester);
    await tester.tap(find.text('Formulário'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('draft')), 'rascunho confidencial');
    h.generation++;
    h.environment = 'environment-b';
    h.publish();
    await tester.pumpAndSettle();
    expect(find.text('rascunho confidencial'), findsNothing);
    expect(find.byKey(const Key('draft')), findsNothing);
    await tester.tap(find.text('Diálogo'));
    await tester.pumpAndSettle();
    expect(find.text('Confirmação antiga'), findsOneWidget);
    h.generation++;
    h.environment = 'environment-a';
    h.publish();
    await tester.pumpAndSettle();
    expect(find.text('Confirmação antiga'), findsNothing);
    expect(h.continued, 0);
    await h.stop(tester);
  });

  testWidgets('R2.2-E same-account relogin rejects continuation before frame', (tester) async {
    final h = _Harness();
    await h.start(tester);
    await tester.tap(find.text('Operação pendente'));
    final previous = h.container.read(operationalUiEpochProvider);
    h.session = 'session-new';
    h.generation++;
    expect(previous.isCurrent, isFalse);
    h.delayed.complete();
    h.publish();
    await tester.pumpAndSettle();
    expect(h.continued, 0);
    expect(find.text('Resposta antiga'), findsNothing);
    expect(identical(previous, h.container.read(operationalUiEpochProvider)), isFalse);
    await h.stop(tester);
  });

  testWidgets('R2.2-E user change closes receipt and logout leaves no old overlay', (tester) async {
    final h = _Harness();
    await h.start(tester);
    await tester.tap(find.text('Comprovante'));
    await tester.pumpAndSettle();
    // A PDF shows its filename in both the toolbar and metadata body.
    expect(find.byType(ReceiptViewModal), findsOneWidget);
    expect(find.text('comprovante-antigo.pdf'), findsNWidgets(2));
    h.user = 'user-b';
    h.session = 'session-b';
    h.generation++;
    h.publish();
    await tester.pumpAndSettle();
    expect(find.byType(ReceiptViewModal, skipOffstage: false), findsNothing);
    expect(find.text('comprovante-antigo.pdf', skipOffstage: false), findsNothing);
    await tester.tap(find.text('Diálogo'));
    await tester.pumpAndSettle();
    h.generation++;
    h.container.read(h.selection.notifier).state = null;
    await tester.pumpAndSettle();
    expect(find.text('Confirmação antiga'), findsNothing);
    expect(h.container.read(operationalUiEpochProvider).isCurrent, isFalse);
    await h.stop(tester);
  });

  testWidgets('R2.2-E equal session context keeps a live draft and local epoch is valid', (tester) async {
    final h = _Harness();
    await h.start(tester);
    await tester.tap(find.text('Formulário'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('draft')), 'rascunho atual');
    final epoch = h.container.read(operationalUiEpochProvider);
    h.publish(); // equivalent scope, like token refresh
    await tester.pumpAndSettle();
    expect(identical(epoch, h.container.read(operationalUiEpochProvider)), isTrue);
    expect(find.text('rascunho atual'), findsOneWidget);
    final local = OperationalUiEpoch(null, enforced: false);
    expect(local.isCurrent, isTrue);
    local.invalidate();
    expect(local.isCurrent, isFalse);
    await h.stop(tester);
  });

  test('R2.2-E invalid receipt context denies requests before SDK access', () async {
    final h = _Harness();
    final scope = h.scope();
    final repo = SupabaseReceiptsRepository(h.client, readScope: () => scope);
    h.generation++;
    final result = await repo.uploadReceipt(
      eventId: '11111111-1111-4111-8111-111111111111',
      paymentId: '22222222-2222-4222-8222-222222222222',
      fileName: 'receipt.pdf', bytes: [1], mimeType: 'application/pdf',
    );
    expect(result.ok, isFalse);
    await expectLater(repo.listForPayment('payment'), throwsStateError);
    expect(await repo.signedDownloadUrl('event/payment/file.pdf'), isNull);
  });
}
