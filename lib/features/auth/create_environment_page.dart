import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_spacing.dart';
import '../../data/identity_providers.dart';
import 'auth_shared.dart';

class CreateEnvironmentPage extends ConsumerStatefulWidget {
  const CreateEnvironmentPage({super.key});

  @override
  ConsumerState<CreateEnvironmentPage> createState() =>
      _CreateEnvironmentPageState();
}

class _CreateEnvironmentPageState extends ConsumerState<CreateEnvironmentPage> {
  final _name = TextEditingController();
  final _city = TextEditingController();
  final _state = TextEditingController();
  final _code = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _city.dispose();
    _state.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = await ref
        .read(identitySessionControllerProvider)
        .createEnvironment(
          name: _name.text,
          city: _city.text,
          state: _state.text,
          code: _code.text.trim().isEmpty ? null : _code.text,
        );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!result.ok) _error = result.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(identitySessionControllerProvider).account;
    return AuthScaffold(
      title: 'Criar ambiente SCT',
      subtitle:
          'Você será o Administrador deste ambiente. Esta ação é explícita e '
          'não ocorre no cadastro da conta.'
          '${account == null ? '' : '\nConta: ${account.email}'}',
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null) AuthErrorBanner(message: _error!),
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: 'Nome do ambiente',
                border: OutlineInputBorder(),
              ),
              validator: (v) {
                if (v == null || v.trim().isEmpty) {
                  return 'Informe o nome do ambiente.';
                }
                return null;
              },
            ),
            const SizedBox(height: AppSpacing.md),
            TextFormField(
              controller: _city,
              decoration: const InputDecoration(
                labelText: 'Cidade',
                border: OutlineInputBorder(),
              ),
              validator: (v) {
                if (v == null || v.trim().isEmpty) return 'Informe a cidade.';
                return null;
              },
            ),
            const SizedBox(height: AppSpacing.md),
            TextFormField(
              controller: _state,
              textCapitalization: TextCapitalization.characters,
              maxLength: 2,
              decoration: const InputDecoration(
                labelText: 'UF',
                border: OutlineInputBorder(),
                counterText: '',
              ),
              validator: (v) {
                if (v == null || v.trim().length < 2) return 'Informe a UF.';
                return null;
              },
            ),
            const SizedBox(height: AppSpacing.md),
            TextFormField(
              controller: _code,
              decoration: const InputDecoration(
                labelText: 'Código (opcional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Criar ambiente e tornar-me Administrador'),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'Convites para ingressar em um ambiente existente serão '
              'implementados em uma etapa futura. Não crie um ambiente novo '
              'se você já foi convidado para outro.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => ref.read(identitySessionControllerProvider).signOut(),
              child: const Text('Sair da conta'),
            ),
          ],
        ),
      ),
    );
  }
}
