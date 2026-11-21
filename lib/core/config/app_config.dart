/// Compile-time and runtime backend configuration.
///
/// Default is local demo mode. Supabase is used only when both credentials
/// are provided *and* `SCT_BACKEND=supabase`.
class AppConfig {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const requestedBackend = String.fromEnvironment(
    'SCT_BACKEND',
    defaultValue: 'local',
  );

  /// Set in `main()` after a successful `Supabase.initialize()`.
  static bool supabaseInitialized = false;
  static String? supabaseInitError;

  static bool get supabaseConfigured =>
      supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;

  static bool get wantsSupabase => requestedBackend.toLowerCase() == 'supabase';

  static bool get canUseSupabase =>
      wantsSupabase && supabaseConfigured && supabaseInitialized;

  /// True when the operator explicitly requested Supabase (`SCT_BACKEND=supabase`),
  /// but credentials are missing or the SDK failed to initialize.
  /// Used to prevent silent fallback to local storage.
  static bool get hasBackendConfigurationError =>
      wantsSupabase && (!supabaseConfigured || !supabaseInitialized);

  static String get backendErrorMessage {
    if (!wantsSupabase) return '';
    if (!supabaseConfigured) {
      return 'O backend remoto Supabase foi explicitamente solicitado (SCT_BACKEND=supabase), '
          'mas as variáveis SUPABASE_URL ou SUPABASE_ANON_KEY não foram informadas via --dart-define. '
          'Para proteger a integridade dos dados, a gravação local foi bloqueada para evitar divergências.';
    }
    if (!supabaseInitialized) {
      return 'Falha ao inicializar o cliente Supabase: ${supabaseInitError ?? "erro desconhecido"}. '
          'Para evitar gravação silenciosa apenas no aparelho, o aplicativo não iniciará em modo local.';
    }
    return '';
  }
}
