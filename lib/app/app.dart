import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/app_config.dart';
import '../core/theme/app_theme.dart';
import '../core/theme/theme_mode_provider.dart';
import '../data/authorization_providers.dart';
import 'backend_configuration_error_page.dart';
import 'router.dart';
import 'operational_ui_boundary.dart';
import '../core/config/beta_in_app_only.dart';
import '../features/notifications/in_app_notification_lifecycle.dart';
import '../features/notifications/push_preferences.dart';

class TransportApp extends ConsumerWidget {
  const TransportApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Etapa F: mantém OperationGuard ligado ao LocalAppStore no modo autenticado.
    ref.watch(operationalAuthorizationBindingProvider);
    final themeMode = ref.watch(themeModeProvider);

    // Backend operacional remoto mal configurado OU auth remota solicitada
    // sem cliente válido — impede fallback silencioso inadequado.
    if (AppConfig.hasConfigurationError) {
      return MaterialApp(
        title: 'Transporte SCT — Erro de Configuração',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: themeMode,
        home: BackendConfigurationErrorPage(
          message: AppConfig.backendErrorMessage,
        ),
      );
    }

    final router = ref.watch(routerProvider);
    final epoch = ref.watch(operationalUiEpochProvider);

    return MaterialApp.router(
      key: ObjectKey(epoch),
      builder: (context, child) => OperationalUiBoundary(
        epoch: epoch,
        child: BetaInAppOnly.pushSuspended
            ? InAppNotificationLifecycleBoundary(
                child: child ?? const SizedBox.shrink())
            : PushLifecycleBoundary(child: child ?? const SizedBox.shrink()),
      ),
      title: 'Transporte SCT',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      routerConfig: router,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('pt', 'BR')],
    );
  }
}
