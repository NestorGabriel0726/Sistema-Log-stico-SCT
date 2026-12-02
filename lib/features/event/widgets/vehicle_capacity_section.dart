import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../domain/models.dart';
import '../operational_typography.dart';

/// Agrupa [VehicleDayStats] na ordem de aparição, sem alterar valores.
List<({String vehicleId, String vehicleName, List<VehicleDayStats> days})>
groupVehicleDayStats(List<VehicleDayStats> stats) {
  final order = <String>[];
  final byVehicle = <String, List<VehicleDayStats>>{};
  final names = <String, String>{};
  for (final s in stats) {
    if (!byVehicle.containsKey(s.vehicleId)) {
      order.add(s.vehicleId);
      byVehicle[s.vehicleId] = <VehicleDayStats>[];
      names[s.vehicleId] = s.vehicleName;
    }
    byVehicle[s.vehicleId]!.add(s);
  }
  return [
    for (final id in order)
      (vehicleId: id, vehicleName: names[id]!, days: byVehicle[id]!),
  ];
}

/// Linha compacta por veículo: vagas e pessoas por dia (E3/E4).
String vehicleCapacityCompactSummary(List<VehicleDayStats> days) {
  return days
      .map((d) {
        final free = d.availableSeats;
        return '${d.dayLabel} Pessoas ${d.peopleTransported} · '
            'Colo ${d.coloCount} · livres $free · '
            '${d.occupied}/${d.capacity} vagas';
      })
      .join(' · ');
}

/// Seção do Dashboard: lotação agrupada por veículo (UX-D3).
///
/// Usa exclusivamente [VehicleDayStats] já calculados — sem totais entre dias.
class VehicleCapacitySection extends StatefulWidget {
  final List<VehicleDayStats> stats;

  const VehicleCapacitySection({super.key, required this.stats});

  @override
  State<VehicleCapacitySection> createState() => _VehicleCapacitySectionState();
}

class _VehicleCapacitySectionState extends State<VehicleCapacitySection> {
  final Set<String> _expandedIds = <String>{};

  void _toggle(String vehicleId) {
    setState(() {
      if (_expandedIds.contains(vehicleId)) {
        _expandedIds.remove(vehicleId);
      } else {
        _expandedIds.add(vehicleId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final groups = groupVehicleDayStats(widget.stats);

    if (groups.isEmpty) return const SizedBox.shrink();

    return Column(
      key: const ValueKey('overview-capacity-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'Lotação dos veículos',
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            // Usa a largura disponível (coluna do Dashboard), não a viewport.
            // ~700px garante dois cards ~340px; em coluna ~480px permanece 1 col.
            final maxW = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            final twoColumns = maxW >= 700;
            if (!twoColumns) {
              return Column(
                children: [
                  for (var i = 0; i < groups.length; i++) ...[
                    if (i > 0) const SizedBox(height: AppSpacing.sm),
                    _VehicleCapacityCard(
                      vehicleId: groups[i].vehicleId,
                      vehicleName: groups[i].vehicleName,
                      days: groups[i].days,
                      expanded: _expandedIds.contains(groups[i].vehicleId),
                      onToggle: () => _toggle(groups[i].vehicleId),
                      isDark: isDark,
                      theme: theme,
                      cs: cs,
                    ),
                  ],
                ],
              );
            }

            final gap = AppSpacing.sm;
            final itemWidth = (maxW - gap) / 2;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final g in groups)
                  SizedBox(
                    width: itemWidth,
                    child: _VehicleCapacityCard(
                      vehicleId: g.vehicleId,
                      vehicleName: g.vehicleName,
                      days: g.days,
                      expanded: _expandedIds.contains(g.vehicleId),
                      onToggle: () => _toggle(g.vehicleId),
                      isDark: isDark,
                      theme: theme,
                      cs: cs,
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _VehicleCapacityCard extends StatelessWidget {
  final String vehicleId;
  final String vehicleName;
  final List<VehicleDayStats> days;
  final bool expanded;
  final VoidCallback onToggle;
  final bool isDark;
  final ThemeData theme;
  final ColorScheme cs;

  const _VehicleCapacityCard({
    required this.vehicleId,
    required this.vehicleName,
    required this.days,
    required this.expanded,
    required this.onToggle,
    required this.isDark,
    required this.theme,
    required this.cs,
  });

  @override
  Widget build(BuildContext context) {
    final summary = vehicleCapacityCompactSummary(days);

    return Container(
      key: ValueKey('overview-capacity-vehicle-$vehicleId'),
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            vehicleName,
            key: ValueKey('overview-capacity-name-$vehicleId'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            summary,
            key: ValueKey('overview-capacity-summary-$vehicleId'),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: OperationalTypography.meta(
              theme.textTheme,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: ValueKey('overview-capacity-toggle-$vehicleId'),
              onPressed: onToggle,
              icon: Icon(
                expanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 18,
              ),
              label: Text(expanded ? 'Ocultar dias' : 'Ver dias'),
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: AppSpacing.xs),
            for (final day in days)
              CapacityBar(
                key: ValueKey('overview-capacity-day-$vehicleId-${day.dayId}'),
                ratio: day.ratio,
                label:
                    '${day.dayLabel} · Pessoas ${day.peopleTransported} · '
                    'Colo ${day.coloCount} · livres ${day.availableSeats}',
                trailing: '${day.occupied}/${day.capacity} vagas',
              ),
          ],
        ],
      ),
    );
  }
}
