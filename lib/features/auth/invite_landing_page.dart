import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_spacing.dart';
import '../../data/identity_providers.dart';
import '../../domain/identity_models.dart';
import 'auth_shared.dart';

class InviteLandingPage extends ConsumerStatefulWidget {
  const InviteLandingPage({
    super.key,
    required this.invitationId,
    required this.token,
  });

  final String invitationId;
  final String token;

  @override
  ConsumerState<InviteLandingPage> createState() => _InviteLandingPageState();
}

class _InviteLandingPageState extends ConsumerState<InviteLandingPage> {
  InvitePeekInfo? _peek;
  String? _error;
  bool _loading = true;
  bool _accepting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  Future<void> _bootstrap() async {
    final controller = ref.read(identitySessionControllerProvider);
    final ctx = PendingInviteContext(
      invitationId: widget.invitationId,
      token: widget.token,
    );
    await controller.setPendingInvite(ctx);
    final peek = await controller.peekInvite(
      invitationId: widget.invitationId,
      token: widget.token,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _peek = peek;
      if (peek == null) {
        _error = 'Convite inválido ou indisponível.';
      } else if (!peek.isPending) {
        _error = 'Este convite não está mais disponível (${peek.status}).';
      }
    });
  }

  Future<void> _accept() async {
    setState(() {
      _accepting = true;
      _error = null;
    });
    final result = await ref
        .read(identitySessionControllerProvider)
        .acceptPendingInvite();
    if (!mounted) return;
    setState(() => _accepting = false);
    if (!result.ok) {
      setState(() => _error = result.message);
      return;
    }
    context.go('/auth/environment');
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(identitySessionControllerProvider);
    final account = controller.account;

    return AuthScaffold(
      title: 'Convite SCT',
      subtitle:
          'Ingresso em um ambiente existente. Nenhum ambiente novo será criado.',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null) AuthErrorBanner(message: _error!),
                if (_peek != null) ...[
                  Text(
                    _peek!.environmentName.isEmpty
                        ? 'Ambiente SCT'
                        : _peek!.environmentName,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text('Destinatário: ${_peek!.emailHint}'),
                  if (_peek!.expiresAt != null)
                    Text(
                      'Validade: ${_peek!.expiresAt!.toLocal()}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    'Ao aceitar, você ingressa com acesso inicial somente de '
                    'visualização. Permissões operacionais serão configuradas '
                    'depois pelo Administrador.',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                if (account == null) ...[
                  FilledButton(
                    onPressed: () => context.go('/auth/login?invite=1'),
                    child: const Text('Entrar para aceitar'),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton(
                    onPressed: () => context.go('/auth/register?invite=1'),
                    child: const Text('Criar conta e aceitar'),
                  ),
                ] else if (_peek?.isPending == true) ...[
                  Text('Conta: ${account.email}'),
                  const SizedBox(height: AppSpacing.md),
                  FilledButton(
                    onPressed: _accepting ? null : _accept,
                    child: _accepting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Aceitar convite'),
                  ),
                ],
              ],
            ),
    );
  }
}
