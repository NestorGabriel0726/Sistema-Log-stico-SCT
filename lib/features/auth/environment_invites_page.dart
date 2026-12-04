import '../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../data/identity_providers.dart';
import '../../data/authorization_providers.dart';
import '../../core/config/backend_mode.dart';
import '../../core/config/supabase_client.dart';
import '../../data/identity_session_controller.dart';
import '../../data/repositories/supabase_invitations_repository.dart';
import '../../domain/identity_models.dart';
import 'auth_shared.dart';

class EnvironmentInvitesPage extends ConsumerStatefulWidget {
  const EnvironmentInvitesPage({super.key});

  @override
  ConsumerState<EnvironmentInvitesPage> createState() =>
      _EnvironmentInvitesPageState();
}

class _EnvironmentInvitesPageState
    extends ConsumerState<EnvironmentInvitesPage> {
  final _email = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  int _expiresInDays = 7;
  bool _busy = false;
  String? _error;
  String? _generatedLink;
  List<EnvironmentInvitation> _items = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    try {
      final items = await ref
          .read(identitySessionControllerProvider)
          .listInvitations();
      if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
      setState(() => _items = items);
    } catch (e) {
      if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
      setState(() => _error = e.toString());
    }
  }

  Future<void> _create() async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
      _generatedLink = null;
    });
    final controller = ref.read(identitySessionControllerProvider);
    final result = await controller.createInvitation(
      email: _email.text,
      expiresInDays: _expiresInDays,
    );
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    setState(() {
      _busy = false;
      if (!result.ok) {
        _error = result.message;
      } else {
        final parsed = parseInvitationCreatePayload(result.message);
        _generatedLink =
            controller.lastInviteLink ??
            (parsed == null
                ? null
                : IdentitySessionController.buildInviteLink(
                    invitationId: parsed.invitationId,
                    token: parsed.token,
                  ));
        _email.clear();
      }
    });
    await _reload();
  }

  Future<void> _copy(String link) async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Link copiado.')));
  }

  Future<void> _revoke(EnvironmentInvitation invite) async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Revogar convite?'),
        content: Text(
          'O convite para ${invite.email} deixará de funcionar imediatamente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Revogar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || !OperationalUiBoundary.isCurrent(context)) return;
    final result = await ref
        .read(identitySessionControllerProvider)
        .revokeInvitation(invite.id);
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    if (!result.ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(result.message)));
    }
    await _reload();
  }

  Future<void> _rotate(EnvironmentInvitation invite) async {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    final result = await ref
        .read(identitySessionControllerProvider)
        .rotateInvitationToken(invite.id);
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return;
    if (!result.ok) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(result.message)));
      return;
    }
    final link = ref.read(identitySessionControllerProvider).lastInviteLink;
    setState(() => _generatedLink = link);
    if (link != null) await _copy(link);
  }

  @override
  Widget build(BuildContext context) {
    final env = ref.watch(identitySessionControllerProvider).environment;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final remote = ref.watch(backendModeProvider) == BackendMode.supabase &&
        ref.watch(supabaseClientProvider) != null;
    final authorized = remote ? ref.watch(authorizationContextProvider).isEnvironmentAdmin : env?.isAdmin == true;
    if (env == null || !authorized) {
      return AuthScaffold(
        title: 'Convites',
        subtitle: 'Apenas o Administrador gerencia convites nesta etapa.',
        child: FilledButton(
          onPressed: () => context.go('/auth/environment'),
          child: const Text('Voltar ao ambiente'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Convites e membros'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go('/auth/environment'),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            children: [
              Text('Ambiente: ${env.name}', style: theme.textTheme.titleMedium),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Os convidados ingressam com acesso inicial somente de '
                'visualização. Não recebem papel de Administrador, Coordenador '
                'nem permissões operacionais.',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpacing.lg),
              if (_error != null) AuthErrorBanner(message: _error!),
              Card(
                elevation: 0,
                color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  side: BorderSide(
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'Novo convite',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        TextFormField(
                          controller: _email,
                          keyboardType: TextInputType.emailAddress,
                          decoration: const InputDecoration(
                            labelText: 'E-mail do convidado',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) {
                              return 'Informe o e-mail.';
                            }
                            if (!isValidEmail(v)) return 'E-mail inválido.';
                            return null;
                          },
                        ),
                        const SizedBox(height: AppSpacing.md),
                        DropdownButtonFormField<int>(
                          // ignore: deprecated_member_use
                          value: _expiresInDays,
                          decoration: const InputDecoration(
                            labelText: 'Validade (dias)',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(value: 1, child: Text('1 dia')),
                            DropdownMenuItem(value: 7, child: Text('7 dias')),
                            DropdownMenuItem(value: 15, child: Text('15 dias')),
                            DropdownMenuItem(value: 30, child: Text('30 dias')),
                          ],
                          onChanged: _busy
                              ? null
                              : (v) {
                                  if (v != null) {
                                    setState(() => _expiresInDays = v);
                                  }
                                },
                        ),
                        const SizedBox(height: AppSpacing.md),
                        FilledButton(
                          onPressed: _busy ? null : _create,
                          child: _busy
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Gerar convite'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_generatedLink != null) ...[
                const SizedBox(height: AppSpacing.md),
                Card(
                  elevation: 0,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('Link do convite (copie e compartilhe):'),
                        const SizedBox(height: AppSpacing.sm),
                        SelectableText(_generatedLink!),
                        const SizedBox(height: AppSpacing.sm),
                        OutlinedButton.icon(
                          onPressed: () => _copy(_generatedLink!),
                          icon: const Icon(Icons.copy),
                          label: const Text('Copiar link'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.xl),
              Text('Convites', style: theme.textTheme.titleMedium),
              const SizedBox(height: AppSpacing.sm),
              if (_items.isEmpty)
                const Text('Nenhum convite neste ambiente.')
              else
                ..._items.map((invite) {
                  return Card(
                    elevation: 0,
                    margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: ListTile(
                      title: Text(invite.email),
                      subtitle: Text(
                        '${invite.status.label} · expira ${invite.expiresAt.toLocal()}',
                      ),
                      trailing: invite.isPending
                          ? Wrap(
                              spacing: 4,
                              children: [
                                IconButton(
                                  tooltip: 'Gerar novo link',
                                  onPressed: () => _rotate(invite),
                                  icon: const Icon(Icons.link),
                                ),
                                IconButton(
                                  tooltip: 'Revogar',
                                  onPressed: () => _revoke(invite),
                                  icon: const Icon(Icons.block),
                                ),
                              ],
                            )
                          : null,
                    ),
                  );
                }),
            ],
          ),
        ),
      ),
    );
  }
}
