import 'package:flutter/foundation.dart';

import 'app_config.dart';

/// Resolve a URL de redirecionamento OAuth / recovery para o Supabase Auth.
///
/// Não embute client IDs nem segredos. Em web usa a origem atual; em plataformas
/// nativas usa um esquema URI próprio (independente do applicationId), sobrescrevível via
/// `--dart-define=SCT_AUTH_REDIRECT_URL=...`.
String resolveAuthRedirectUrl() {
  final override = AppConfig.authRedirectUrl.trim();
  if (override.isNotEmpty) return override;

  if (kIsWeb) {
    final uri = Uri.base;
    return uri.origin;
  }

  // Deep link registrado no AndroidManifest / Info.plist (configuração externa
  // ainda necessária no painel Supabase / Google Cloud).
  return 'com.projetonestor.transportlogistics://login-callback/';
}
