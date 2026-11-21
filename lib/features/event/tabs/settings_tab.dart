import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_mode_provider.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
import 'settings_visuals.dart';

class SettingsTab extends ConsumerStatefulWidget {
  final TransportEvent event;
  const SettingsTab({super.key, required this.event});

  @override
  ConsumerState<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends ConsumerState<SettingsTab> {
  List<EventStaffMember>? _team;
  bool _loadingTeam = false;
  late bool _captainCheckin;
  late bool _helperCheckin;

  @override
  void initState() {
    super.initState();
    _captainCheckin = widget.event.captainCheckinEnabled;
    _helperCheckin = widget.event.helperCheckinEnabled;
    _loadTeam();
  }

  Future<void> _loadTeam() async {
    setState(() => _loadingTeam = true);
    final eventsRepo = ref.read(eventsRepositoryProvider);
    final team = await eventsRepo.getEventTeam(widget.event.id);
    if (mounted) {
      setState(() {
        _team = team;
        _loadingTeam = false;
      });
    }
  }

  Future<void> _updateCheckinSettings({bool? captain, bool? helper}) async {
    final newCap = captain ?? _captainCheckin;
    final newHelp = helper ?? _helperCheckin;
    setState(() {
      _captainCheckin = newCap;
      _helperCheckin = newHelp;
    });

    final eventsRepo = ref.read(eventsRepositoryProvider);
    final result = await eventsRepo.updateCheckInSettings(
      eventId: widget.event.id,
      captainCheckinEnabled: newCap,
      helperCheckinEnabled: newHelp,
    );
    if (!result.ok && mounted) {
      await showStoreMessage(context, result);
    }
  }

  Future<void> _editPermissions(EventStaffMember member) async {
    var manageAlloc = member.canManageAllocations;
    var viewFinance = member.canViewFinancial;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            return AlertDialog(
              title: Text('Permissões: ${member.fullName}'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    title: const Text('Gerenciar alocações'),
                    subtitle: const Text(
                      'Permite alocar, realocar e registrar desistências',
                    ),
                    value: manageAlloc,
                    onChanged: (val) => setDialogState(() => manageAlloc = val),
                  ),
                  SwitchListTile(
                    title: const Text('Visualizar financeiro'),
                    subtitle: const Text(
                      'Permite ver valores e relatórios de pagamento',
                    ),
                    value: viewFinance,
                    onChanged: (val) => setDialogState(() => viewFinance = val),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Cancelar'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Salvar'),
                ),
              ],
            );
          },
        );
      },
    );

    if (confirmed == true && mounted) {
      final eventsRepo = ref.read(eventsRepositoryProvider);
      final id = member.userId ?? member.personId;
      if (id != null) {
        final result = await eventsRepo.updateStaffPermissions(
          widget.event.id,
          id,
          {
            'can_manage_allocations': manageAlloc,
            'can_view_financial': viewFinance,
          },
        );
        if (mounted) {
          await showStoreMessage(context, result);
          _loadTeam();
        }
      }
    }
  }

  Future<void> _removeMember(EventStaffMember member) async {
    if (member.role == UserRole.coordinator) {
      final coordCount =
          _team?.where((m) => m.role == UserRole.coordinator).length ?? 0;
      if (coordCount <= 1) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Não é possível remover o único coordenador do evento.',
            ),
          ),
        );
        return;
      }
    }

    final confirmed = await confirmDialog(
      context,
      'Deseja remover "${member.fullName}" da equipe deste evento?',
      title: 'Remover membro',
    );

    if (confirmed && mounted) {
      final eventsRepo = ref.read(eventsRepositoryProvider);
      final id = member.userId ?? member.personId;
      if (id != null) {
        final result = await eventsRepo.removeEventStaff(widget.event.id, id);
        if (mounted) {
          await showStoreMessage(context, result);
          _loadTeam();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(localStoreProvider);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        // Seção: Equipe e permissões
        _SettingsSection(
          title: 'Equipe e permissões',
          icon: Icons.shield_outlined,
          children: [
            if (_loadingTeam)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.lg),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_team == null || _team!.isEmpty)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.md),
                child: Text('Nenhum membro da equipe registrado.'),
              )
            else
              ..._team!.map((member) {
                final roleName = member.role.label;
                final veh = member.assignedVehicleName;
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: member.role == UserRole.coordinator
                        ? AppColors.primary.withValues(alpha: 0.15)
                        : AppColors.info.withValues(alpha: 0.15),
                    child: Icon(
                      member.role == UserRole.coordinator
                          ? Icons.admin_panel_settings_outlined
                          : Icons.person_outline,
                      color: member.role == UserRole.coordinator
                          ? AppColors.primary
                          : AppColors.info,
                      size: 20,
                    ),
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          member.fullName,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Builder(
                        builder: (context) {
                          final badge = settingsRoleBadgeColors(
                            role: member.role,
                            isDark: isDark,
                          );
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: badge.background,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              roleName,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: badge.foreground,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (member.email.isNotEmpty)
                        Text(
                          member.email,
                          style: const TextStyle(fontSize: 12),
                        ),
                      if (veh != null && veh.isNotEmpty)
                        Text(
                          'Veículo: $veh',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: AppColors.brand,
                          ),
                        ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 4,
                        children: [
                          _PermissionChip(
                            label: 'Alocações',
                            isGranted: member.canManageAllocations,
                          ),
                          _PermissionChip(
                            label: 'Financeiro',
                            isGranted: member.canViewFinancial,
                          ),
                        ],
                      ),
                    ],
                  ),
                  trailing: PopupMenuButton<String>(
                    onSelected: (val) {
                      if (val == 'permissions') {
                        _editPermissions(member);
                      } else if (val == 'remove') {
                        _removeMember(member);
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'permissions',
                        child: Row(
                          children: [
                            Icon(Icons.security_outlined, size: 18),
                            SizedBox(width: 8),
                            Text('Alterar permissões'),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'remove',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: AppColors.danger,
                            ),
                            SizedBox(width: 8),
                            Text(
                              'Remover da equipe',
                              style: TextStyle(color: AppColors.danger),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),

        // Seção: permissões de check-in
        _SettingsSection(
          title: 'Controle de Check-in da Equipe',
          icon: Icons.how_to_reg_outlined,
          children: [
            SwitchListTile(
              title: const Text('Capitão pode fazer check-in'),
              subtitle: const Text(
                'Libera o perfil Capitão para registrar entrada/saída no ônibus',
              ),
              value: _captainCheckin,
              onChanged: (v) => _updateCheckinSettings(captain: v),
            ),
            Divider(
              height: 1,
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
            SwitchListTile(
              title: const Text('Ajudante do capitão pode fazer check-in'),
              subtitle: const Text(
                'Libera o perfil Ajudante para registrar entrada/saída no ônibus',
              ),
              value: _helperCheckin,
              onChanged: (v) => _updateCheckinSettings(helper: v),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),

        // Seção: Aparência e Tema
        _SettingsSection(
          title: 'Aparência e Tema',
          icon: Icons.palette_outlined,
          children: [
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Selecione a aparência do aplicativo:',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.light,
                        icon: Icon(Icons.light_mode_outlined),
                        label: Text('Claro'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        icon: Icon(Icons.dark_mode_outlined),
                        label: Text('Escuro'),
                      ),
                      ButtonSegment(
                        value: ThemeMode.system,
                        icon: Icon(Icons.brightness_auto_outlined),
                        label: Text('Automático'),
                      ),
                    ],
                    selected: {ref.watch(themeModeProvider)},
                    onSelectionChanged: (Set<ThemeMode> newSelection) {
                      ref
                          .read(themeModeProvider.notifier)
                          .setMode(newSelection.first);
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),

        // Seção: dados de demonstração
        _SettingsSection(
          title: 'Dados de demonstração',
          icon: Icons.restore_outlined,
          children: [
            ListTile(
              leading: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppColors.dangerBg,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: const Icon(
                  Icons.restore_rounded,
                  size: 18,
                  color: AppColors.danger,
                ),
              ),
              title: const Text('Restaurar dados de demonstração'),
              subtitle: const Text(
                'Substitui todos os dados locais pelos dados de exemplo. Esta ação não pode ser desfeita.',
              ),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () async {
                final ok = await confirmDialog(
                  context,
                  'Isso substitui todos os dados locais pelo exemplo. Seus eventos, passagens e histórico serão apagados.',
                  title: 'Restaurar demonstração',
                );
                if (ok && context.mounted) {
                  await store.resetDemo();
                  _loadTeam();
                }
              },
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xxl),
      ],
    );
  }
}

class _PermissionChip extends StatelessWidget {
  final String label;
  final bool isGranted;

  const _PermissionChip({required this.label, required this.isGranted});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final colors = settingsPermissionChipColors(
      isGranted: isGranted,
      isDark: isDark,
      colorScheme: cs,
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isGranted ? Icons.check : Icons.close,
            size: 12,
            color: colors.foreground,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: colors.foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<Widget> children;

  const _SettingsSection({
    required this.title,
    required this.icon,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        side: BorderSide(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: AppColors.brand),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  title,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(color: AppColors.brand),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
          ...children,
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// showVehicleSheet — bottom sheet de criação/edição de veículo com paradas
// ─────────────────────────────────────────────────────────────────────────────
