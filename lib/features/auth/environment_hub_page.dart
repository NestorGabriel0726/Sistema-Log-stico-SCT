import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../data/identity_providers.dart';
import '../../data/authorization_providers.dart';
import '../../core/config/backend_mode.dart';
import '../../core/config/supabase_client.dart';
import '../../domain/identity_models.dart';
import '../notifications/notification_center.dart';
import 'auth_shared.dart';

class EnvironmentHubPage extends ConsumerWidget {
  const EnvironmentHubPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(identitySessionControllerProvider);
    final account = controller.account;
    final env = controller.environment;
    final remote = ref.watch(backendModeProvider) == BackendMode.supabase &&
        ref.watch(supabaseClientProvider) != null;
    final authority = remote ? ref.watch(authorizationHydrationProvider) : null;
    final ctx = authority?.effectiveContext;
    final ready = !remote || (authority!.isReady && ctx!.hasValidSession &&
        ctx.userId == account?.id && ctx.congregationId == env?.environmentId);
    final admin = remote ? ready && ctx!.isEnvironmentAdmin : env?.isAdmin == true;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (account == null || env == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    void openOperations([String? eventId]) {
      final result = controller.enterLocalOperations();
      if (!result.ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(result.message)),
        );
        return;
      }
      context.go(eventId == null ? '/events' : '/events/$eventId');
    }

    return AuthScaffold(
      title: 'Ambiente SCT',
      subtitle: 'Conta autenticada e ambiente associado.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (remote && ready)
            Align(
              alignment: Alignment.centerRight,
              child: NotificationBell(onOpenEvent: (id) => openOperations(id)),
            ),
          Card(
            elevation: 0,
            color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              side: BorderSide(
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(env.name, style: theme.textTheme.titleLarge),
                  const SizedBox(height: AppSpacing.xs),
                  Text('${env.city} / ${env.state}'),
                  const SizedBox(height: AppSpacing.sm),
                  Chip(
                    label: Text(!ready ? 'Acesso não confirmado' : remote
                        ? (admin ? 'Administrador' : 'Membro') : env.role.label),
                    backgroundColor: AppColors.brand.withValues(alpha: 0.12),
                    labelStyle: const TextStyle(
                      color: AppColors.brandDark,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text('Conta', style: theme.textTheme.labelLarge),
                  Text(account.fullName),
                  Text(account.email),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: isDark
                  ? AppColors.warning.withValues(alpha: 0.12)
                  : AppColors.warning.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            ),
            child: Text(
              'Os dados operacionais (eventos, passageiros, passagens, check-in) '
              'neste dispositivo ainda são locais e não constituem uma base '
              'compartilhada entre usuários. A sincronização remota será '
              'habilitada em etapas futuras.',
              style: theme.textTheme.bodySmall,
            ),
          ),
          if (!admin) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              'Seu acesso operacional depende das atribuições do ambiente. '
              'Administradores e Coordenadores gerenciam perfis em '
              '“Usuários, perfis e acessos”.',
              style: theme.textTheme.bodySmall,
            ),
          ],
          if (remote && !ready) TextButton(
            onPressed: () => ref.read(authorizationHydrationProvider.notifier).reconcile(),
            child: const Text('Confirmar acesso novamente'),
          ),
          const SizedBox(height: AppSpacing.lg),
          OutlinedButton.icon(
            onPressed: ready ? () => context.go('/auth/access') : null,
            icon: const Icon(Icons.manage_accounts_outlined),
            label: const Text('Usuários, perfis e acessos'),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (admin)
            OutlinedButton.icon(
              onPressed: () => context.go('/auth/invites'),
              icon: const Icon(Icons.person_add_alt_1_outlined),
              label: const Text('Convites e membros'),
            ),
          if (admin) const SizedBox(height: AppSpacing.sm),
          FilledButton(
            onPressed: !ready ? null : () => openOperations(),
            child: const Text('Abrir painel operacional (dados locais)'),
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton(
            onPressed: () async {
              await controller.signOut();
            },
            child: const Text('Sair'),
          ),
        ],
      ),
    );
  }
}
