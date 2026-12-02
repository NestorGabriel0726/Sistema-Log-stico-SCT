import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/local_app_store.dart';
import '../../data/providers.dart';
import '../../data/repositories/store_change_stream.dart';
import '../identity_models.dart';
import '../models.dart';
import 'auth_repository.dart';

/// Autenticação do modo demo local. Não cria ambientes remotos.
class LocalAuthRepository implements AuthRepository {
  LocalAuthRepository(this._store);

  final LocalAppStore _store;

  @override
  AppUser? get currentUser => _store.user;

  @override
  AuthAccount? get currentAccount => null;

  @override
  EnvironmentMembership? get currentEnvironment => null;

  @override
  bool get supportsRemotePasswordAuth => false;

  @override
  bool get supportsGoogleAuth => false;

  @override
  bool get supportsPasswordRecovery => false;

  @override
  Stream<AppUser?> get userChanges =>
      storeChangeStream(_store, () => _store.user);

  @override
  Stream<IdentitySession> get identityChanges async* {
    yield IdentitySession.empty;
  }

  @override
  Future<StoreResult> signInLocal({
    required String name,
    required UserRole role,
    String? assignedVehicleId,
  }) async {
    if (name.trim().isEmpty) {
      return const StoreResult.error('Informe o nome.');
    }
    _store.signIn(name: name, role: role, assignedVehicleId: assignedVehicleId);
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> signUp({
    required String fullName,
    required String email,
    required String password,
  }) async {
    return const StoreResult.error(
      'Cadastro por e-mail está disponível apenas com autenticação Supabase '
      '(SCT_AUTH_MODE=supabase).',
    );
  }

  @override
  Future<StoreResult> signInWithPassword({
    required String email,
    required String password,
  }) async {
    return const StoreResult.error(
      'Autenticação por e-mail está disponível apenas no modo Supabase Auth.',
    );
  }

  @override
  Future<StoreResult> signInWithGoogle() async {
    return const StoreResult.error(
      'Login com Google está disponível apenas com autenticação Supabase.',
    );
  }

  @override
  Future<StoreResult> requestPasswordReset({required String email}) async {
    return const StoreResult.error(
      'Recuperação de senha requer autenticação Supabase.',
    );
  }

  @override
  Future<List<EnvironmentMembership>> listMyEnvironments() async => const [];

  @override
  Future<StoreResult> createEnvironment({
    required String name,
    required String city,
    required String state,
    String? code,
  }) async {
    return const StoreResult.error(
      'Criação de ambiente SCT requer autenticação remota.',
    );
  }

  @override
  Future<StoreResult> selectEnvironment(String environmentId) async {
    return const StoreResult.error(
      'Seleção de ambiente requer autenticação remota.',
    );
  }

  @override
  Future<void> signOut() async {
    _store.signOut();
  }

  @override
  Future<IdentitySession> restoreSession() async => IdentitySession.empty;
}

final localAuthRepositoryProvider = Provider<AuthRepository>((ref) {
  return LocalAuthRepository(ref.watch(localStoreProvider));
});
