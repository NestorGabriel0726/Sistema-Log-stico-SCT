import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/beta_in_app_only.dart';
import '../../data/push_client_providers.dart';
import '../../domain/repositories/notification_devices_repository.dart';
import 'push_client_controller.dart';

/// Retain one scoped controller across screens and observe app lifecycle.
class PushLifecycleBoundary extends ConsumerStatefulWidget {
  const PushLifecycleBoundary({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<PushLifecycleBoundary> createState() => _PushLifecycleBoundaryState();
}
class _PushLifecycleBoundaryState extends ConsumerState<PushLifecycleBoundary> with WidgetsBindingObserver {
  @override
  void initState() { super.initState(); WidgetsBinding.instance.addObserver(this); }
  @override
  void dispose() { WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = ref.read(pushClientControllerProvider);
    if (controller != null) unawaited(controller.lifecycle(foreground: state == AppLifecycleState.resumed));
  }
  @override
  Widget build(BuildContext context) {
    ref.watch(pushClientControllerProvider);
    return widget.child;
  }
}

class PushPreferencesButton extends ConsumerWidget {
  const PushPreferencesButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (BetaInAppOnly.pushSuspended) return const SizedBox.shrink();
    final controller = ref.watch(pushClientControllerProvider);
    if (controller == null || !controller.isCurrent) return const SizedBox.shrink();
    return IconButton(
      key: const Key('push-preferences'), tooltip: 'Preferências de notificações',
      icon: const Icon(Icons.settings_outlined),
      onPressed: () {
        if (!controller.isCurrent) return;
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PushPreferencesPage()));
      },
    );
  }
}

class PushPreferencesPage extends ConsumerWidget {
  const PushPreferencesPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(pushClientControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Preferências de notificações')),
      body: SafeArea(child: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: controller == null ? const Text('Contexto indisponível.') :
          ListenableBuilder(listenable: controller, builder: (context, _) {
            final state = controller.state;
            final text = switch (state) {
              PushClientState.disabled => 'Desativadas',
              PushClientState.denied => 'Permissão negada',
              PushClientState.registering => 'Validando dispositivo…',
              PushClientState.simulated => 'Ativadas em simulação',
              PushClientState.unavailable => 'Contexto indisponível',
              PushClientState.revocationPending => 'Revogação pendente. Entre novamente após reconectar.',
            };
            return ListView(padding: const EdgeInsets.all(24), children: [
              const Text('Notificações Push', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 20)),
              const SizedBox(height: 12),
              const Text('A ativação é opcional. A central de notificações continua funcionando sem Push.'),
              const SizedBox(height: 12),
              Text(text, key: const Key('push-state')),
              if (!controller.adapter.available) const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('Entrega Push ainda indisponível nesta plataforma. Nenhuma permissão do sistema será solicitada.'),
              ),
              if (controller.busy) const LinearProgressIndicator(),
              const SizedBox(height: 12),
              FilledButton(
                key: const Key('push-enable'),
                onPressed: controller.canEnable ? () async {
                  final approved = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
                    title: const Text('Ativar notificações simuladas?'),
                    content: const Text('Autorizo o registro simulado deste dispositivo neste ambiente. Posso revogar a autorização a qualquer momento. Nenhuma entrega real será feita.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancelar')),
                      FilledButton(key: const Key('push-consent-confirm'), onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Autorizar')),
                    ],
                  ));
                  if (approved == true && context.mounted && controller.isCurrent) await controller.enable();
                } : null,
                child: const Text('Ativar simulação'),
              ),
              if (controller.enabled && controller.adapter.platform == NotificationDevicePlatform.web)
                OutlinedButton(onPressed: controller.busy ? null : () => unawaited(controller.simulateWebWakeup()),
                  child: const Text('Simular atualização Web')),
              OutlinedButton(
                key: const Key('push-disable'),
                onPressed: controller.isCurrent && state != PushClientState.revocationPending && state != PushClientState.unavailable
                    ? () => unawaited(controller.disable()) : null,
                child: const Text('Revogar autorização'),
              ),
            ]);
          }),
      ))),
    );
  }
}
