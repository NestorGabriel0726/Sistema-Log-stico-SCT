import '../identity_models.dart';
import '../models.dart';

abstract class AuthRepository {
  /// Compatibilidade com o fluxo demo local (Welcome → LocalAppStore).
  AppUser? get currentUser;

  Stream<AppUser?> get userChanges;

  /// Conta autenticada remota (null no modo demo local puro).
  AuthAccount? get currentAccount;

  /// Ambiente SCT selecionado (membership ativa).
  EnvironmentMembership? get currentEnvironment;

  Stream<IdentitySession> get identityChanges;

  bool get supportsRemotePasswordAuth;

  bool get supportsGoogleAuth;

  bool get supportsPasswordRecovery;

  /// Demo / local identification used by the welcome screen.
  Future<StoreResult> signInLocal({
    required String name,
    required UserRole role,
    String? assignedVehicleId,
  });

  /// Cadastro remoto (Supabase Auth). Não cria ambiente automaticamente.
  Future<StoreResult> signUp({
    required String fullName,
    required String email,
    required String password,
  });

  /// Supabase Auth. Must not be used with hardcoded demo passwords.
  Future<StoreResult> signInWithPassword({
    required String email,
    required String password,
  });

  /// OAuth Google via Supabase. Depende de configuração externa no painel.
  Future<StoreResult> signInWithGoogle();

  Future<StoreResult> requestPasswordReset({required String email});

  Future<List<EnvironmentMembership>> listMyEnvironments();

  /// Cria ambiente SCT e associa o usuário autenticado como ADMIN (servidor).
  Future<StoreResult> createEnvironment({
    required String name,
    required String city,
    required String state,
    String? code,
  });

  Future<StoreResult> selectEnvironment(String environmentId);

  Future<void> signOut();

  /// Rehidrata sessão a partir do SDK (tokens gerenciados pelo Supabase).
  Future<IdentitySession> restoreSession();
}
