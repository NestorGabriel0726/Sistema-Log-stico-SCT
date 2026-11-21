import 'package:flutter/material.dart';

/// Hierarquia tipográfica das telas operacionais (check-in, passagens,
/// overview, histórico e formulário), alinhada ao TextTheme global.
///
/// Referência (sem redesign):
/// - nomes / info principal: titleSmall (16)
/// - conteúdo: bodyMedium (14)
/// - secundário: bodySmall (13)
/// - metadados / legendas: labelSmall (12)
/// - microtexto relevante: evitar (< 12)
abstract final class OperationalTypography {
  /// Tamanho mínimo aceitável para texto operacional legível.
  static const double minReadable = 12;

  static TextStyle? passengerName(TextTheme t) =>
      t.titleSmall?.copyWith(fontWeight: FontWeight.w700);

  static TextStyle? primaryInfo(TextTheme t) =>
      t.bodyMedium?.copyWith(fontWeight: FontWeight.w600);

  static TextStyle? content(TextTheme t, {Color? color}) =>
      t.bodyMedium?.copyWith(color: color);

  static TextStyle? secondary(
    TextTheme t, {
    Color? color,
    FontWeight? weight,
  }) => t.bodySmall?.copyWith(color: color, fontWeight: weight);

  static TextStyle? meta(TextTheme t, {Color? color, FontWeight? weight}) =>
      t.labelSmall?.copyWith(color: color, fontWeight: weight);

  static TextStyle? sectionTitle(TextTheme t) =>
      t.titleSmall?.copyWith(fontWeight: FontWeight.w700);

  static TextStyle? financialLabel(TextTheme t, ColorScheme cs) =>
      t.labelSmall?.copyWith(color: cs.onSurfaceVariant);

  static TextStyle? financialValue(TextTheme t, {Color? color}) =>
      t.bodyMedium?.copyWith(fontWeight: FontWeight.w700, color: color);

  static TextStyle? activityTitle(TextTheme t) =>
      t.bodyMedium?.copyWith(fontWeight: FontWeight.w600);

  static TextStyle? activityMeta(TextTheme t, ColorScheme cs) =>
      t.bodySmall?.copyWith(color: cs.onSurfaceVariant);

  static TextStyle? chartValue(TextTheme t, {Color? color}) =>
      t.bodyMedium?.copyWith(fontWeight: FontWeight.w700, color: color);

  static TextStyle? chartLabel(TextTheme t, ColorScheme cs) =>
      t.labelSmall?.copyWith(color: cs.onSurfaceVariant);

  static TextStyle? checkAction(TextTheme t, {required Color color}) =>
      t.bodyMedium?.copyWith(fontWeight: FontWeight.w700, color: color);

  static TextStyle? formHint(TextTheme t, ColorScheme cs) =>
      t.bodySmall?.copyWith(color: cs.onSurfaceVariant);

  static TextStyle? formBanner(TextTheme t, {required Color color}) => t
      .bodySmall
      ?.copyWith(height: 1.3, fontWeight: FontWeight.w500, color: color);

  /// Garante que um estilo efetivo não fique abaixo do mínimo operacional.
  static double effectiveSize(
    TextStyle? style, {
    double fallback = minReadable,
  }) {
    return style?.fontSize ?? fallback;
  }
}
