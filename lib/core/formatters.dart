import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../domain/models.dart';

abstract class AppFormatters {
  static final _currency = NumberFormat.currency(
    locale: 'pt_BR',
    symbol: r'R$',
  );
  static final _date = DateFormat('dd/MM/yyyy');
  static final _dateShort = DateFormat('dd/MM');

  static String cents(int value) => _currency.format(value / 100);

  static String date(DateTime d) => _date.format(d);

  /// Data curta `dd/MM` (rótulos de gráfico / espaço reduzido).
  static String dayMonth(DateTime d) => _dateShort.format(d);

  static String dateRange(DateTime start, DateTime end) =>
      '${_dateShort.format(start)} – ${_dateShort.format(end)}';

  static String weekday(DateTime d) => switch (d.weekday) {
    DateTime.monday => 'Segunda-feira',
    DateTime.tuesday => 'Terça-feira',
    DateTime.wednesday => 'Quarta-feira',
    DateTime.thursday => 'Quinta-feira',
    DateTime.friday => 'Sexta-feira',
    DateTime.saturday => 'Sábado',
    _ => 'Domingo',
  };

  static FinancialStatus fromCode(String code) => switch (code) {
    'NOT_APPLICABLE' => FinancialStatus.notApplicable,
    'UNPAID' => FinancialStatus.unpaid,
    'PARTIALLY_PAID' => FinancialStatus.partial,
    'PAID' => FinancialStatus.paid,
    _ => FinancialStatus.overpaid,
  };
}

class CentsInputFormatter extends TextInputFormatter {
  const CentsInputFormatter();

  static final _currencyFormatter = NumberFormat.currency(
    locale: 'pt_BR',
    symbol: '',
    decimalDigits: 2,
  );

  static int parseCents(String text) {
    final digitsOnly = text.replaceAll(RegExp(r'\D'), '');
    return int.tryParse(digitsOnly) ?? 0;
  }

  static String formatCents(int cents) {
    return _currencyFormatter.format(cents / 100).trim();
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digitsOnly = newValue.text.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.isEmpty) {
      return const TextEditingValue(
        text: '0,00',
        selection: TextSelection.collapsed(offset: 4),
      );
    }
    final cents = int.tryParse(digitsOnly) ?? 0;
    final formatted = formatCents(cents);
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}

class DocumentInputFormatter extends TextInputFormatter {
  final String? documentType;
  const DocumentInputFormatter({this.documentType = 'CPF'});

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (documentType == 'CPF') {
      final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
      if (digits.length > 11) return oldValue;
      final buffer = StringBuffer();
      for (var i = 0; i < digits.length; i++) {
        if (i == 3 || i == 6) buffer.write('.');
        if (i == 9) buffer.write('-');
        buffer.write(digits[i]);
      }
      final str = buffer.toString();
      return TextEditingValue(
        text: str,
        selection: TextSelection.collapsed(offset: str.length),
      );
    } else if (documentType == 'RG') {
      // Aceita formatos padrão brasileiros como XX.XXX.XXX-X e XX.XXX.XXX-XX (até 10 dígitos alfanuméricos)
      final clean = newValue.text.replaceAll(RegExp(r'[^0-9a-zA-Z]'), '');
      if (clean.length > 10) return oldValue;
      final buffer = StringBuffer();
      for (var i = 0; i < clean.length; i++) {
        if (i == 2 || i == 5) buffer.write('.');
        if (i == 8) buffer.write('-');
        buffer.write(clean[i]);
      }
      final str = buffer.toString();
      return TextEditingValue(
        text: str,
        selection: TextSelection.collapsed(offset: str.length),
      );
    }
    return newValue;
  }
}
