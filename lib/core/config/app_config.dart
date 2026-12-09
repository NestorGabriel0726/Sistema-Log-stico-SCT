/// Compile-time and runtime backend / auth configuration.
///
/// Operational persistence (`SCT_BACKEND`) and authentication (`SCT_AUTH_MODE`)
/// are independent. Enabling Supabase Auth does **not** switch operational
/// repositories to remote.
class AppConfig {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const requestedBackend = String.fromEnvironment(
    'SCT_BACKEND',
    defaultValue: 'local',
  );

  /// Authentication provider selector. Default keeps the local demo Welcome flow.
  /// Set `SCT_AUTH_MODE=supabase` (with URL/anon key) to use remote identity.
  static const requestedAuth = String.fromEnvironment(
    'SCT_AUTH_MODE',
    defaultValue: 'local',
  );

  /// Release transport selection is deliberately off until the migration,
  /// maintenance and rollout gates are approved. This is not authorization.
  static const financialSnapshotEnabled = bool.fromEnvironment(
    'SCT_FINANCIAL_SNAPSHOT', defaultValue: false,
  );

  /// Optional OAuth redirect override (mobile/desktop deep link or web URL).
  /// When empty, the app derives a platform-appropriate default.
  static const authRedirectUrl = String.fromEnvironment(
    'SCT_AUTH_REDIRECT_URL',
  );

  /// Set in `main()` after a successful `Supabase.initialize()`.
  static bool supabaseInitialized = false;
  static String? supabaseInitError;

  static bool get supabaseConfigured =>
      supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  static bool get wantsSupabase => requestedBackend.toLowerCase() == 'supabase';

  static bool get wantsSupabaseAuth =>
      requestedAuth.toLowerCase() == 'supabase';

  /// Client SDK must initialize when either auth or operational backend needs it.
  static bool get wantsSupabaseClient => wantsSupabase || wantsSupabaseAuth;

  static bool get canUseSupabase =>
      wantsSupabase && supabaseConfigured && supabaseInitialized;

  static bool get canUseSupabaseAuth =>
      wantsSupabaseAuth && supabaseConfigured && supabaseInitialized;

  /// True when the operator explicitly requested Supabase (`SCT_BACKEND=supabase`),
  /// but credentials are missing or the SDK failed to initialize.
  /// Used to prevent silent fallback to local storage.
  static bool get hasBackendConfigurationError =>
      wantsSupabase && (!supabaseConfigured || !supabaseInitialized);

  /// Auth-only misconfiguration (operational backend may remain local).
  static bool get hasAuthConfigurationError =>
      wantsSupabaseAuth && (!supabaseConfigured || !supabaseInitialized);

  static bool get hasConfigurationError =>
      hasBackendConfigurationError || hasAuthConfigurationError;

  static String get backendErrorMessage {
    if (hasBackendConfigurationError) {
      if (!supabaseConfigured) {
        return 'O backend remoto Supabase foi explicitamente solicitado (SCT_BACKEND=supabase), '
            'mas as variáveis SUPABASE_URL ou SUPABASE_ANON_KEY não foram informadas via --dart-define. '
            'Para proteger a integridade dos dados, a gravação local foi bloqueada para evitar divergências.';
      }
      return 'Falha ao inicializar o cliente Supabase: ${supabaseInitError ?? "erro desconhecido"}. '
          'Para evitar gravação silenciosa apenas no aparelho, o aplicativo não iniciará em modo local.';
    }
    if (hasAuthConfigurationError) {
      if (!supabaseConfigured) {
        return 'A autenticação remota foi solicitada (SCT_AUTH_MODE=supabase), '
            'mas SUPABASE_URL ou SUPABASE_ANON_KEY não foram informadas via --dart-define.';
      }
      return 'Falha ao inicializar o cliente Supabase para autenticação: '
          '${supabaseInitError ?? "erro desconhecido"}.';
    }
    return '';
  }
}
