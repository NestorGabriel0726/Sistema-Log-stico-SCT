import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Seleciona um passageiro no slot do editor de destinações.
Future<void> selectPaymentBeneficiaryPassenger(
  WidgetTester tester, {
  required int slotIndex,
  required String passengerName,
}) async {
  final dropdown = find.byKey(
    ValueKey('payment-passenger-dropdown-$slotIndex'),
  );
  expect(dropdown, findsOneWidget);
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(passengerName).last);
  await tester.pumpAndSettle();
}

/// Adiciona um novo slot de passageiro no editor.
Future<void> addPaymentBeneficiarySlot(WidgetTester tester) async {
  final add = find.byKey(const ValueKey('add-payment-passenger-slot'));
  expect(add, findsOneWidget);
  await tester.ensureVisible(add);
  await tester.tap(add);
  await tester.pumpAndSettle();
}
