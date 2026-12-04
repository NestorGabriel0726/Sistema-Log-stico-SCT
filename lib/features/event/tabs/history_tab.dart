import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/providers.dart';
import '../../../core/config/backend_mode.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../operational_typography.dart';

class HistoryTab extends ConsumerStatefulWidget {
  final String eventId;
  const HistoryTab({super.key, required this.eventId});

  @override
  ConsumerState<HistoryTab> createState()=>_HistoryTabState();
}
class _HistoryTabState extends ConsumerState<HistoryTab> {
  int _count=100;
  @override
  Widget build(BuildContext context) {
    final remote=ref.watch(backendModeProvider)==BackendMode.supabase;
    late final List<ActivityEntry> items;
    if(remote){
      final access=ref.watch(eventEffectiveAccessProvider(widget.eventId));
      if(!access.isReady||!access.canManageEvent)return const EmptyState(icon:Icons.lock_outline,
        title:'Histórico restrito',subtitle:'Somente a coordenação autorizada pode consultar este histórico.');
      final data=ref.watchOperational(eventActivityProvider((widget.eventId,_count)));
      if(data.hasError)return EmptyState(icon:Icons.cloud_off_outlined,title:'Histórico indisponível',
        subtitle:'Não foi possível confirmar os registros remotos.',
        action:TextButton(onPressed:()=>ref.invalidate(eventActivityProvider((widget.eventId,_count))),child:const Text('Atualizar')));
      if(data.isLoading||!data.hasValue)return const Center(child:CircularProgressIndicator());
      items=data.requireValue;
    }else{
      items=ref.watch(localStoreProvider).activityForEvent(widget.eventId);
    }
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    if (items.isEmpty) {
      return const EmptyState(
        icon: Icons.history_outlined,
        title: 'Sem histórico ainda',
        subtitle: 'As ações da equipe aparecerão aqui.',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.md),
      itemCount: items.length + (remote && items.length==_count && _count<1000?1:0),
      separatorBuilder: (_, __) => Divider(
        height: 1,
        color: isDark ? AppColors.borderDark : AppColors.borderLight,
        indent: 48,
      ),
      itemBuilder: (context, i) {
        if(i==items.length)return TextButton(onPressed:()=>setState(()=>_count+=100),child:const Text('Carregar registros anteriores'));
        final a = items[i];
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          leading: CircleAvatar(
            radius: 16,
            backgroundColor: AppColors.brand.withValues(alpha: 0.1),
            child: Text(
              a.actorName.isNotEmpty ? a.actorName[0].toUpperCase() : '?',
              style: OperationalTypography.meta(
                theme.textTheme,
                color: isDark ? AppColors.brandLight : AppColors.brand,
                weight: FontWeight.w700,
              ),
            ),
          ),
          title: Text(
            a.message,
            style: OperationalTypography.activityTitle(theme.textTheme),
          ),
          subtitle: Text(
            '${a.actorName} · ${AppFormatters.date(a.at)}',
            style: OperationalTypography.activityMeta(theme.textTheme, cs),
          ),
        );
      },
    );
  }
}
