import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/money_cents_field.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpField(
    WidgetTester tester, {
    required int valueCents,
    ValueChanged<int>? onChanged,
    ThemeData? theme,
    Size size = const Size(400, 800),
    double textScale = 1.0,
    bool enabled = true,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: (theme ?? AppTheme.light).brightness == Brightness.dark
            ? ThemeMode.dark
            : ThemeMode.light,
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: MoneyCentsField(
                valueCents: valueCents,
                labelText: 'Valor da diária',
                enabled: enabled,
                onChanged: onChanged,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('MoneyCentsField — exibição e conversão', () {
    test('helpers estáticos formatam e parseiam sem double', () {
      expect(MoneyCentsField.formatDisplay(3150), '31,50');
      expect(MoneyCentsField.formatDisplay(5000), '50,00');
      expect(MoneyCentsField.formatDisplay(100), '1,00');
      expect(MoneyCentsField.formatDisplay(0), '0,00');
      expect(MoneyCentsField.formatWithPrefix(3150), 'R\$ 31,50');
      expect(MoneyCentsField.formatWithPrefix(5000), 'R\$ 50,00');
      expect(MoneyCentsField.formatWithPrefix(100), 'R\$ 1,00');
      expect(MoneyCentsField.formatWithPrefix(0), 'R\$ 0,00');

      expect(MoneyCentsField.parseCents('31,50'), 3150);
      expect(MoneyCentsField.parseCents('R\$ 31,50'), 3150);
      expect(MoneyCentsField.parseCents('1.250,50'), 125050);
      expect(MoneyCentsField.parseCents('0,00'), 0);
    });

    testWidgets('1) 3150 centavos exibidos como R\$ 31,50', (tester) async {
      await pumpField(tester, valueCents: 3150);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('money-cents-field')),
      );
      expect(field.controller!.text, '31,50');
      expect(field.decoration?.prefixText, 'R\$ ');
      expect(find.textContaining('R\$'), findsWidgets);
    });

    testWidgets('2) 5000 centavos exibidos como R\$ 50,00', (tester) async {
      await pumpField(tester, valueCents: 5000);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('money-cents-field')),
      );
      expect(field.controller!.text, '50,00');
      expect(MoneyCentsField.formatWithPrefix(5000), 'R\$ 50,00');
    });

    testWidgets('3) 100 centavos exibidos como R\$ 1,00', (tester) async {
      await pumpField(tester, valueCents: 100);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('money-cents-field')),
      );
      expect(field.controller!.text, '1,00');
    });

    testWidgets('4) valor zero', (tester) async {
      await pumpField(tester, valueCents: 0);
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('money-cents-field')),
      );
      expect(field.controller!.text, '0,00');
      expect(MoneyCentsField.parseCents(field.controller!.text), 0);
    });

    testWidgets('5) digitação sequencial interpreta centavos', (tester) async {
      final values = <int>[];
      await pumpField(tester, valueCents: 0, onChanged: values.add);

      final finder = find.byKey(const ValueKey('money-cents-field'));
      await tester.enterText(finder, '1');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '0,01');
      expect(values.last, 1);

      await tester.enterText(finder, '15');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '0,15');
      expect(values.last, 15);

      await tester.enterText(finder, '3150');
      await tester.pump();
      expect(tester.widget<TextField>(finder).controller!.text, '31,50');
      expect(values.last, 3150);
    });

    testWidgets('6) preserva duas casas decimais', (tester) async {
      await pumpField(tester, valueCents: 5000);
      final text = tester
          .widget<TextField>(find.byKey(const ValueKey('money-cents-field')))
          .controller!
          .text;
      expect(text.contains(','), isTrue);
      expect(text.split(',').last.length, 2);
      expect(text, '50,00');
    });

    testWidgets('7) conversão exata para centavos', (tester) async {
      int? last;
      await pumpField(tester, valueCents: 0, onChanged: (v) => last = v);
      await tester.enterText(
        find.byKey(const ValueKey('money-cents-field')),
        '125050',
      );
      await tester.pump();
      expect(last, 125050);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('money-cents-field')))
            .controller!
            .text,
        '1.250,50',
      );
      // Sem double: parse = só dígitos.
      expect(CentsInputFormatter.parseCents('1.250,50'), 125050);
    });

    testWidgets('11) tema claro e escuro', (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await pumpField(tester, valueCents: 3150, theme: theme);
        final field = tester.widget<TextField>(
          find.byKey(const ValueKey('money-cents-field')),
        );
        expect(field.controller!.text, '31,50');
        expect(find.byType(MoneyCentsField), findsOneWidget);
      }
    });

    testWidgets('12) responsividade e acessibilidade', (tester) async {
      final overflows = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (details) {
        final text = details.toString();
        if (text.contains('A RenderFlex overflowed')) {
          overflows.add(text);
          return;
        }
        previous?.call(details);
      };

      for (final size in const [
        Size(360, 800),
        Size(430, 900),
        Size(768, 1024),
      ]) {
        for (final scale in [1.0, 1.3]) {
          await pumpField(
            tester,
            valueCents: 3150,
            size: size,
            textScale: scale,
          );
          expect(find.byType(MoneyCentsField), findsOneWidget);
          expect(find.byType(Semantics), findsWidgets);
          final field = tester.widget<TextField>(
            find.byKey(const ValueKey('money-cents-field')),
          );
          expect(field.decoration?.labelText, 'Valor da diária');
          expect(field.decoration?.prefixText, 'R\$ ');
        }
      }

      FlutterError.onError = previous;
      expect(overflows, isEmpty);
    });
  });
}
