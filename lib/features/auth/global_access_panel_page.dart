import '../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../data/authorization_providers.dart';
import '../../data/identity_providers.dart';
import '../../domain/authorization/authorization_hydration.dart';
import '../../domain/authorization/authorization_models.dart';
import '../../domain/authorization/sct_permission.dart';
import '../../domain/identity_models.dart';

// Administrative UI must follow the hydrated authority, not the cached role
// in the identity session (which can be downgraded without a new login).
bool _canManageAccess(AuthorizationSnapshot snap) {
  final ctx = snap.effectiveContext;
  return ctx.hasValidSession && ctx.membershipActive &&
      (ctx.isEnvironmentAdmin || ctx.assignments.any((a) =>
          a.isActive && a.userId == ctx.userId &&
          a.congregationId == ctx.congregationId &&
          a.role == EventAccessRole.coordinator));
}

/// Painel global (antes do evento): Usuários · Perfis · Acessos.
class GlobalAccessPanelPage extends ConsumerStatefulWidget {
  const GlobalAccessPanelPage({super.key});

  @override
  ConsumerState<GlobalAccessPanelPage> createState() =>
      _GlobalAccessPanelPageState();
}

class _GlobalAccessPanelPageState extends ConsumerState<GlobalAccessPanelPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(authorizationHydrationProvider.notifier).reconcile();
    });
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final identity = ref.watch(identitySessionControllerProvider);
    final snap = ref.watch(authorizationHydrationProvider);
    final env = identity.environment;
    final ctx = snap.effectiveContext;
    final sameScope = ctx.userId == identity.account?.id &&
        ctx.congregationId == env?.environmentId;
    final canManage = sameScope && _canManageAccess(snap);
    final isAdmin = canManage && ctx.isEnvironmentAdmin;

    if (env == null || identity.account == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (snap.isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!canManage) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Acessos'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.go('/auth/environment'),
          ),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  snap.hasError
                      ? 'Falha ao carregar autorizações. Operações protegidas permanecem bloqueadas.'
                      : 'Somente Administradores e Coordenadores podem gerenciar usuários, perfis e acessos neste ambiente.',
                  textAlign: TextAlign.center,
                ),
                TextButton(
                  onPressed: () => ref.read(authorizationHydrationProvider.notifier).reconcile(),
                  child: const Text('Atualizar'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Usuários e permissões'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go('/auth/environment'),
        ),
        actions: [
          IconButton(
            tooltip: 'Atualizar',
            onPressed: () =>
                ref.read(authorizationHydrationProvider.notifier).reconcile(),
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'Usuários'),
            Tab(text: 'Perfis'),
            Tab(text: 'Eventos'),
          ],
        ),
      ),
      body: Column(
        children: [
          if (snap.isLoading)
            const LinearProgressIndicator(minHeight: 2)
          else if (snap.hasError)
            MaterialBanner(
              content: Text(
                'Falha ao carregar autorizações. Operações protegidas '
                'permanecem bloqueadas.\n${snap.errorMessage ?? ''}',
              ),
              actions: [
                TextButton(
                  onPressed: () => ref
                      .read(authorizationHydrationProvider.notifier)
                      .reconcile(),
                  child: const Text('Tentar de novo'),
                ),
              ],
            ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _UsersTab(snap: snap, isDark: isDark),
                _ProfilesTab(snap: snap, isAdmin: isAdmin),
                _EventsAccessTab(snap: snap, isAdmin: isAdmin),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: () => _openAssignSheet(context, isAdmin, ctx.userId!, ctx.congregationId!),
              icon: const Icon(Icons.person_add_alt_1),
              label: const Text('Nova atribuição'),
            )
          : null,
    );
  }

  Future<void> _openAssignSheet(
    BuildContext context, bool isAdmin, String userId, String congregationId,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AssignAccessSheet(
        isAdmin: isAdmin, userId: userId, congregationId: congregationId,
      ),
    );
  }
}

class _UsersTab extends ConsumerWidget {
  const _UsersTab({required this.snap, required this.isDark});

  final AuthorizationSnapshot snap;
  final bool isDark;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (snap.members.isEmpty) {
      return const Center(child: Text('Nenhum membro carregado.'));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.md),
      itemCount: snap.members.length,
      separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.sm),
      itemBuilder: (context, i) {
        final m = snap.members[i];
        final userAssignments = snap.assignments
            .where((a) => a.userId == m.userId && a.isActive)
            .toList();
        return Card(
          elevation: 0,
          color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
            side: BorderSide(
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
          child: ExpansionTile(
            title: Text(m.fullName.isEmpty ? m.email : m.fullName),
            subtitle: Text('${m.email} · ${m.role.label} · ${m.status}'),
            children: [
              if (userAssignments.isEmpty)
                const ListTile(
                  dense: true,
                  title: Text('Sem atribuições operacionais ativas.'),
                )
              else
                ...userAssignments.map(
                  (a) => ListTile(
                    dense: true,
                    title: Text(a.role.label),
                    subtitle: Text(
                      '${a.scopeKind.sqlCode}'
                      '${a.eventIds.isEmpty ? '' : ' · ${a.eventIds.length} evento(s)'}'
                      '${a.authorizedVehicleIds.isEmpty ? '' : ' · ${a.authorizedVehicleIds.length} veículo(s)'}',
                    ),
                    trailing: IconButton(
                      tooltip: 'Revogar',
                      icon: const Icon(Icons.link_off),
                      onPressed: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Revogar atribuição?'),
                            content: Text(
                              'Remover ${a.role.label} de ${m.fullName}?',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancelar'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Revogar'),
                              ),
                            ],
                          ),
                        );
                        if (ok != true || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
                        final latest = ref.read(authorizationHydrationProvider);
                        if (!_canManageAccess(latest) ||
                            latest.effectiveContext.userId != snap.context.userId ||
                            latest.effectiveContext.congregationId != snap.context.congregationId) {
                          return;
                        }
                        final result = await ref
                            .read(authorizationHydrationProvider.notifier)
                            .runMutating(
                              () => ref
                                  .read(accessAssignmentsRepositoryProvider)
                                  .revoke(a.id),
                            );
                        if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              result.ok
                                  ? 'Atribuição revogada.'
                                  : result.message,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              if (userAssignments.isNotEmpty)
                ...userAssignments
                    .where(
                      (a) =>
                          a.role == EventAccessRole.coordinatorHelper &&
                          a.eventIds.isNotEmpty,
                    )
                    .map(
                      (a) => _EffectiveAccessTile(
                        userId: m.userId,
                        eventId: a.eventIds.first,
                        snap: snap,
                      ),
                    ),
            ],
          ),
        );
      },
    );
  }
}

class _EffectiveAccessTile extends ConsumerWidget {
  const _EffectiveAccessTile({
    required this.userId,
    required this.eventId,
    required this.snap,
  });

  final String userId;
  final String eventId;
  final AuthorizationSnapshot snap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = EffectiveAccessView.fromContext(
      context: AuthorizationContext(
        userId: userId,
        congregationId: snap.context.congregationId,
        isEnvironmentAdmin: false,
        isCongregationMember: true,
        membershipActive: true,
        assignments: snap.assignments.where((a) => a.userId == userId).toList(),
        eventCongregationIds: snap.context.eventCongregationIds,
        vehicleEventIds: snap.context.vehicleEventIds,
      ),
      eventId: eventId,
      userId: userId,
      resolver: ref.watch(permissionResolverProvider),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        0,
        AppSpacing.md,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Acesso efetivo ($eventId)',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text('Visualização de passagens: sempre liberada'),
          const Text('Informações financeiras: sempre liberada'),
          ...coordinatorHelperOperationalPermissions.map((p) {
            final on = view.operationalFlags[p] == true;
            return Text('${_opLabel(p)}: ${on ? 'sim' : 'não'}');
          }),
        ],
      ),
    );
  }
}

String _opLabel(SctPermission p) => switch (p) {
  SctPermission.registerPassages => 'Registrar passagens',
  SctPermission.editPassages => 'Editar passagens',
  SctPermission.deletePassages => 'Excluir passagens',
  SctPermission.createVehicles => 'Criar veículos',
  SctPermission.allocatePassengers => 'Alocar passageiros',
  SctPermission.exportLists => 'Exportar listas',
  SctPermission.performCheckIn => 'Realizar check-in',
  SctPermission.performCheckOut => 'Realizar check-out',
  SctPermission.designateCaptain => 'Designar Capitães',
  SctPermission.designateHelper => 'Designar Ajudantes',
  _ => p.sqlCode,
};

class _ProfilesTab extends StatelessWidget {
  const _ProfilesTab({required this.snap, required this.isAdmin});

  final AuthorizationSnapshot snap;
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    final active = snap.assignments.where((a) => a.isActive).toList();
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        const ListTile(
          title: Text('Administrador'),
          subtitle: Text(
            'Papel global do ambiente (congregation_members). '
            'Não é atribuição operacional configurável aqui.',
          ),
        ),
        if (!isAdmin)
          const ListTile(
            dense: true,
            title: Text(
              'Como Coordenador, você só gerencia perfis subordinados '
              'nos eventos sob sua responsabilidade.',
            ),
          ),
        const Divider(),
        if (active.isEmpty)
          const Padding(
            padding: EdgeInsets.all(AppSpacing.md),
            child: Text('Nenhuma atribuição operacional ativa.'),
          )
        else
          ...active.map(
            (a) => Card(
              child: ListTile(
                title: Text(a.role.label),
                subtitle: Text(
                  'Usuário ${a.userId}\n'
                  'Escopo ${a.scopeKind.sqlCode}'
                  '${a.role == EventAccessRole.coordinatorHelper ? '\n10 permissões configuráveis · leitura financeira permanente' : ''}'
                  '${a.role == EventAccessRole.captainHelper ? '\nCheck-in: ${a.checkInAuthorized} · Check-out: ${a.checkOutAuthorized}' : ''}'
                  '${a.authorizedVehicleIds.isNotEmpty ? '\nVeículos: ${a.authorizedVehicleIds.length}' : ''}',
                ),
                isThreeLine: true,
              ),
            ),
          ),
      ],
    );
  }
}

class _EventsAccessTab extends StatelessWidget {
  const _EventsAccessTab({required this.snap, required this.isAdmin});

  final AuthorizationSnapshot snap;
  final bool isAdmin;

  @override
  Widget build(BuildContext context) {
    if (snap.events.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.lg),
          child: Text(
            'Nenhum evento de metadado disponível neste ambiente. '
            'Escopos ALL_EVENTS ainda cobrem eventos futuros quando atribuídos.',
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(AppSpacing.md),
      itemCount: snap.events.length,
      itemBuilder: (context, i) {
        final e = snap.events[i];
        final related = snap.assignments
            .where(
              (a) =>
                  a.isActive &&
                  (a.scopeKind == AssignmentScopeKind.allEvents ||
                      a.eventIds.contains(e.id)),
            )
            .toList();
        return Card(
          child: ExpansionTile(
            title: Text(e.title),
            subtitle: Text(e.id),
            children: [
              if (related.isEmpty)
                const ListTile(
                  dense: true,
                  title: Text('Sem atribuições cobrindo este evento.'),
                )
              else
                ...related.map(
                  (a) => ListTile(
                    dense: true,
                    title: Text('${a.role.label} · ${a.userId}'),
                    subtitle: Text(a.scopeKind.sqlCode),
                  ),
                ),
              if (!isAdmin)
                const ListTile(
                  dense: true,
                  title: Text(
                    'Delegação limitada aos eventos que você coordena.',
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _AssignAccessSheet extends ConsumerStatefulWidget {
  const _AssignAccessSheet({
    required this.isAdmin, required this.userId, required this.congregationId,
  });

  final bool isAdmin;
  final String userId;
  final String congregationId;

  @override
  ConsumerState<_AssignAccessSheet> createState() => _AssignAccessSheetState();
}

class _AssignAccessSheetState extends ConsumerState<_AssignAccessSheet> {
  String? _userId;
  EventAccessRole _role = EventAccessRole.coordinatorHelper;
  AssignmentScopeKind _scope = AssignmentScopeKind.specificEvent;
  final Set<String> _eventIds = {};
  final Set<String> _vehicleIds = {};
  final Map<SctPermission, bool> _flags = {
    for (final p in coordinatorHelperOperationalPermissions) p: false,
  };
  bool _helperCheckIn = false;
  bool _helperCheckOut = false;
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final snap = ref.watch(authorizationHydrationProvider);
    final identity = ref.watch(identitySessionControllerProvider);
    final env = identity.environment;
    final ctx = snap.effectiveContext;
    if (env == null || identity.account?.id != widget.userId ||
        env.environmentId != widget.congregationId ||
        ctx.userId != widget.userId || ctx.congregationId != widget.congregationId ||
        !_canManageAccess(snap) || ctx.isEnvironmentAdmin != widget.isAdmin) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: Text('As permissões ou o ambiente mudaram. Feche e reabra esta tela.'),
      );
    }
    final bottom = MediaQuery.viewInsetsOf(context).bottom;

    final roles = widget.isAdmin
        ? EventAccessRole.values
        : EventAccessRole.values
              .where((r) => r != EventAccessRole.coordinator)
              .toList();

    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md + bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Nova atribuição',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: AppSpacing.md),
            DropdownButtonFormField<String>(
              // ignore: deprecated_member_use
              value: _userId,
              decoration: const InputDecoration(labelText: 'Membro'),
              items: snap.members
                  .where(
                    (m) => m.role != EnvironmentRole.admin || widget.isAdmin,
                  )
                  .map(
                    (m) => DropdownMenuItem(
                      value: m.userId,
                      child: Text(
                        m.fullName.isEmpty ? m.email : m.fullName,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (v) => setState(() => _userId = v),
            ),
            const SizedBox(height: AppSpacing.sm),
            DropdownButtonFormField<EventAccessRole>(
              // ignore: deprecated_member_use
              value: _role,
              decoration: const InputDecoration(labelText: 'Perfil'),
              items: roles
                  .map((r) => DropdownMenuItem(value: r, child: Text(r.label)))
                  .toList(),
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  _role = v;
                  if (v == EventAccessRole.coordinator) {
                    _scope = AssignmentScopeKind.specificEvent;
                  }
                });
              },
            ),
            const SizedBox(height: AppSpacing.sm),
            DropdownButtonFormField<AssignmentScopeKind>(
              // ignore: deprecated_member_use
              value: _scope,
              decoration: const InputDecoration(labelText: 'Escopo'),
              items: [
                if (widget.isAdmin)
                  const DropdownMenuItem(
                    value: AssignmentScopeKind.allEvents,
                    child: Text('Todos os eventos (inclui futuros)'),
                  ),
                const DropdownMenuItem(
                  value: AssignmentScopeKind.selectedEvents,
                  child: Text('Eventos selecionados'),
                ),
                const DropdownMenuItem(
                  value: AssignmentScopeKind.specificEvent,
                  child: Text('Evento específico'),
                ),
              ],
              onChanged: (v) {
                if (v == null) return;
                if (!widget.isAdmin && v == AssignmentScopeKind.allEvents) {
                  return;
                }
                setState(() => _scope = v);
              },
            ),
            if (_scope != AssignmentScopeKind.allEvents) ...[
              const SizedBox(height: AppSpacing.sm),
              Text('Eventos', style: Theme.of(context).textTheme.labelLarge),
              ...snap.events.map(
                (e) => CheckboxListTile(
                  dense: true,
                  value: _eventIds.contains(e.id),
                  title: Text(e.title),
                  onChanged: (on) {
                    setState(() {
                      if (on == true) {
                        if (_scope == AssignmentScopeKind.specificEvent) {
                          _eventIds
                            ..clear()
                            ..add(e.id);
                        } else {
                          _eventIds.add(e.id);
                        }
                      } else {
                        _eventIds.remove(e.id);
                      }
                    });
                  },
                ),
              ),
            ],
            if (_role == EventAccessRole.coordinatorHelper) ...[
              const SizedBox(height: AppSpacing.sm),
              const ListTile(
                dense: true,
                title: Text('Visualização financeira e de passagens'),
                subtitle: Text(
                  'Sempre ativa para este perfil. Não pode ser desligada.',
                ),
              ),
              ...coordinatorHelperOperationalPermissions.map(
                (p) => SwitchListTile(
                  dense: true,
                  title: Text(_opLabel(p)),
                  value: _flags[p] == true,
                  onChanged: (v) => setState(() => _flags[p] = v),
                ),
              ),
            ],
            if (_role == EventAccessRole.busCaptain ||
                _role == EventAccessRole.captainHelper) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Veículos autorizados',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              ...snap.vehicles
                  .where(
                    (v) =>
                        _scope == AssignmentScopeKind.allEvents ||
                        _eventIds.contains(v.eventId),
                  )
                  .map(
                    (v) => CheckboxListTile(
                      dense: true,
                      value: _vehicleIds.contains(v.id),
                      title: Text(v.name),
                      subtitle: Text('Evento ${v.eventId}'),
                      onChanged: (on) {
                        setState(() {
                          if (on == true) {
                            _vehicleIds.add(v.id);
                          } else {
                            _vehicleIds.remove(v.id);
                          }
                        });
                      },
                    ),
                  ),
            ],
            if (_role == EventAccessRole.captainHelper) ...[
              SwitchListTile(
                dense: true,
                title: const Text('Autorizar check-in'),
                subtitle: const Text('Desabilitado por padrão'),
                value: _helperCheckIn,
                onChanged: (v) => setState(() => _helperCheckIn = v),
              ),
              SwitchListTile(
                dense: true,
                title: const Text('Autorizar check-out'),
                subtitle: const Text('Desabilitado por padrão'),
                value: _helperCheckOut,
                onChanged: (v) => setState(() => _helperCheckOut = v),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            FilledButton(
              onPressed: _saving
                  ? null
                  : () async {
                      if (!OperationalUiBoundary.isCurrent(context)) return;
                      final latest = ref.read(authorizationHydrationProvider);
                      final latestCtx = latest.effectiveContext;
                      if (_userId == null || !_canManageAccess(latest) ||
                          latestCtx.userId != widget.userId ||
                          latestCtx.congregationId != widget.congregationId ||
                          latestCtx.isEnvironmentAdmin != widget.isAdmin) return;
                      setState(() => _saving = true);
                      final vehicleMap = {
                        for (final v in snap.vehicles)
                          if (_vehicleIds.contains(v.id)) v.id: v.eventId,
                      };
                      final result = await ref
                          .read(authorizationHydrationProvider.notifier)
                          .runMutating(
                            () => ref
                                .read(accessAssignmentsRepositoryProvider)
                                .assign(
                                  congregationId: env.environmentId,
                                  userId: _userId!,
                                  role: _role,
                                  scopeKind: _scope,
                                  eventIds: _eventIds.toList(),
                                  permissions:
                                      _role == EventAccessRole.coordinatorHelper
                                      ? _flags
                                      : const {},
                                  vehicleIds: _vehicleIds.toList(),
                                  checkInAuthorized: _helperCheckIn,
                                  checkOutAuthorized: _helperCheckOut,
                                ),
                          );
                      if (!context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                      // Garante veículos persistidos via RPC dedicada quando remoto.
                      if (result.ok &&
                          _vehicleIds.isNotEmpty &&
                          (result.message.isNotEmpty &&
                              result.message != 'OK')) {
                        await ref
                            .read(accessAssignmentsRepositoryProvider)
                            .setAuthorizedVehicles(
                              assignmentId: result.message,
                              vehicleIds: _vehicleIds.toList(),
                              vehicleEventIds: vehicleMap,
                            );
                        if (!context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                        await ref
                            .read(authorizationHydrationProvider.notifier)
                            .reconcile();
                      }
                      if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
                      setState(() => _saving = false);
                      Navigator.pop(context);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            result.ok ? 'Atribuição criada.' : result.message,
                          ),
                        ),
                      );
                    },
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Confirmar'),
            ),
          ],
        ),
      ),
    );
  }
}
