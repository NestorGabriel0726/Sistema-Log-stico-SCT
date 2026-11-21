import 'package:flutter/material.dart';

import '../../../core/formatters.dart';
import '../../../domain/models.dart';

/// Campo de data civil (`YYYY-MM-DD`) com seletor e exibição DD/MM/AAAA.
class CivilDateField extends StatelessWidget {
  final String label;
  final CivilDate? value;
  final ValueChanged<CivilDate> onChanged;
  final bool enabled;
  final String? helperText;
  final IconData icon;

  const CivilDateField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.helperText,
    this.icon = Icons.calendar_today_outlined,
  });

  Future<void> _pick(BuildContext context) async {
    if (!enabled) return;
    final initial = value?.asLocalDateTime ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      locale: const Locale('pt', 'BR'),
    );
    if (picked == null) return;
    onChanged(CivilDate.fromLocalDateTime(picked));
  }

  @override
  Widget build(BuildContext context) {
    final display = value == null
        ? 'Selecionar data'
        : AppFormatters.date(value!.asLocalDateTime);
    return InkWell(
      onTap: enabled ? () => _pick(context) : null,
      borderRadius: BorderRadius.circular(8),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          helperText: helperText,
          prefixIcon: Icon(icon, size: 20),
          suffixIcon: enabled
              ? const Icon(Icons.edit_calendar_outlined, size: 20)
              : null,
        ),
        child: Text(
          display,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
            color: enabled
                ? null
                : Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
      ),
    );
  }
}
