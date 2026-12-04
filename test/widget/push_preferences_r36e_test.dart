import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/push_client_providers.dart';
import 'package:transport_logistics/features/notifications/push_preferences.dart';
import '../unit/push_client_r36e_test.dart' show PushHarness;

void main() {
  testWidgets('R3.6-E explicit opt-in confirmation, cancel and revoke', (tester) async {
    final h=PushHarness(); addTearDown(h.close);
    await tester.pumpWidget(ProviderScope(
      overrides:[pushClientControllerProvider.overrideWith((_) => h.controller)],
      child:const MaterialApp(home:PushPreferencesPage()),
    ));
    expect(h.adapter.requests,0);
    await tester.tap(find.byKey(const Key('push-enable'))); await tester.pumpAndSettle();
    await tester.tap(find.text('Cancelar')); await tester.pumpAndSettle();
    expect(h.adapter.requests,0);
    await tester.tap(find.byKey(const Key('push-enable'))); await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('push-consent-confirm'))); await tester.pumpAndSettle();
    expect(find.text('Ativadas em simulação'),findsOneWidget);
    await tester.tap(find.byKey(const Key('push-disable'))); await tester.pumpAndSettle();
    expect(find.text('Desativadas'),findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(),isNull);
  });
  testWidgets('R3.6-E unavailable platform shows disabled activation', (tester) async {
    final h=PushHarness(); addTearDown(h.close); h.adapter.available=false;
    await tester.pumpWidget(ProviderScope(
      overrides:[pushClientControllerProvider.overrideWith((_) => h.controller)],
      child:const MaterialApp(home:PushPreferencesPage()),
    ));
    expect(tester.widget<FilledButton>(find.byKey(const Key('push-enable'))).onPressed,isNull);
    expect(find.textContaining('Entrega Push ainda indisponível'),findsOneWidget);
    expect(h.calls,isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
