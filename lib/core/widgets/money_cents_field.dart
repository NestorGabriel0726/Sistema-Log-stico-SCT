import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../formatters.dart';

/// Campo monetário reutilizável baseado em centavos inteiros.
///
/// - Exibe o valor no padrão brasileiro (`31,50`) com prefixo `R$`.
/// - Digitação interpretada como centavos via [CentsInputFormatter].
/// - Entrada e saída sempre em `int` (centavos), sem `double` como fonte
///   de verdade.
class MoneyCentsField extends StatefulWidget {
  /// Valor atual em centavos.
  final int valueCents;

  /// Notifica cada alteração válida em centavos.
  final ValueChanged<int>? onChanged;

  final String labelText;
  final String? helperText;

  /// Quando informado, tem prioridade sobre [helperText] (estado inválido).
  final String? errorText;
  final String? hintText;
  final bool enabled;
  final bool autofocus;
  final TextInputAction? textInputAction;
  final VoidCallback? onEditingComplete;
  final String? semanticLabel;

  /// Ícone opcional à esquerda do prefixo `R$`.
  final IconData? leadingIcon;

  /// Chave do [TextField] interno. Padrão: `money-cents-field`.
  /// Use valor distinto quando houver vários campos na mesma tela.
  final Key? textFieldKey;

  const MoneyCentsField({
    super.key,
    required this.valueCents,
    this.onChanged,
    this.labelText = 'Valor',
    this.helperText,
    this.errorText,
    this.hintText,
    this.enabled = true,
    this.autofocus = false,
    this.textInputAction,
    this.onEditingComplete,
    this.semanticLabel,
    this.leadingIcon = Icons.attach_money_rounded,
    this.textFieldKey,
  });

  /// Texto de exibição sem o prefixo `R$` (ex.: `31,50`).
  static String formatDisplay(int cents) =>
      CentsInputFormatter.formatCents(cents);

  /// Converte o texto digitado (com ou sem `R$`) em centavos.
  static int parseCents(String text) => CentsInputFormatter.parseCents(text);

  /// Rótulo completo para testes/acessibilidade (ex.: `R$ 31,50`).
  static String formatWithPrefix(int cents) => 'R\$ ${formatDisplay(cents)}';

  @override
  State<MoneyCentsField> createState() => _MoneyCentsFieldState();
}

class _MoneyCentsFieldState extends State<MoneyCentsField> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: MoneyCentsField.formatDisplay(widget.valueCents),
    );
    _focusNode = FocusNode(debugLabel: 'MoneyCentsField');
  }

  @override
  void didUpdateWidget(covariant MoneyCentsField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.valueCents == widget.valueCents) return;
    final current = MoneyCentsField.parseCents(_controller.text);
    if (current == widget.valueCents) return;
    // Sincroniza quando o valor externo muda sem edição local.
    final formatted = MoneyCentsField.formatDisplay(widget.valueCents);
    _controller.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleChanged(String _) {
    final cents = MoneyCentsField.parseCents(_controller.text);
    widget.onChanged?.call(cents);
  }

  @override
  Widget build(BuildContext context) {
    final hasError =
        widget.errorText != null && widget.errorText!.trim().isNotEmpty;
    final displayValue = MoneyCentsField.formatWithPrefix(
      MoneyCentsField.parseCents(_controller.text),
    );
    // Inclui a mensagem de erro no rótulo semântico (não depende só de cor).
    final semanticsLabel = hasError
        ? '${widget.semanticLabel ?? widget.labelText}: $displayValue. '
              'Inválido: ${widget.errorText}'
        : (widget.semanticLabel ?? '${widget.labelText}: $displayValue');

    return Semantics(
      textField: true,
      label: semanticsLabel,
      value: displayValue,
      enabled: widget.enabled,
      child: TextField(
        key: widget.textFieldKey ?? const ValueKey('money-cents-field'),
        controller: _controller,
        focusNode: _focusNode,
        enabled: widget.enabled,
        autofocus: widget.autofocus,
        keyboardType: TextInputType.number,
        textInputAction: widget.textInputAction,
        onEditingComplete: widget.onEditingComplete,
        inputFormatters: const <TextInputFormatter>[CentsInputFormatter()],
        onChanged: _handleChanged,
        decoration: InputDecoration(
          labelText: widget.labelText,
          helperText: hasError ? null : widget.helperText,
          errorText: hasError ? widget.errorText : null,
          hintText: widget.hintText ?? '0,00',
          prefixText: r'R$ ',
          prefixIcon: widget.leadingIcon == null
              ? null
              : Icon(widget.leadingIcon, size: 20),
        ),
      ),
    );
  }
}
