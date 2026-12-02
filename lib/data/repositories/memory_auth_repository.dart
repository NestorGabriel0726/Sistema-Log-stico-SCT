import 'dart:async';
import 'dart:math';

import '../../domain/identity_models.dart';
import '../../domain/models.dart';
import '../../domain/repositories/auth_repository.dart';

/// Repositório em memória para testes da Etapa A (sem rede / sem Supabase).
///
/// Simula as regras de `create_sct_environment`: ADMIN só para o usuário da
/// sessão; bloqueio se já houver membership; criação atômica conta≠ambiente.
class MemoryAuthRepository implements AuthRepository {
  MemoryAuthRepository({Random? random}) : _random = random ?? Random(42);

  final Random _random;
  final Map<String, _StoredAccount> _accountsByEmail = {};
  final Map<String, AuthAccount> _accountsById = {};
  final Map<String, List<EnvironmentMembership>> _membershipsByUser = {};
  final Set<String> _lockedUsers = {};

  AuthAccount? _session;
  EnvironmentMembership? _selected;
  final _controller = StreamController<IdentitySession>.broadcast();

  @override
  AppUser? get currentUser {
    final account = _session;
    if (account == null) return null;
    return AppUser(
      id: account.id,
      name: account.fullName,
      email: account.email,
      role: _selected?.isAdmin == true
          ? UserRole.coordinator
          : UserRole.captainHelper,
    );
  }

  @override
  AuthAccount? get currentAccount => _session;

  @override
  EnvironmentMembership? get currentEnvironment => _selected;

  @override
  bool get supportsRemotePasswordAuth => true;

  @override
  bool get supportsGoogleAuth => false;

  @override
  bool get supportsPasswordRecovery => true;

  @override
  Stream<AppUser?> get userChanges async* {
    yield currentUser;
    await for (final _ in identityChanges) {
      yield currentUser;
    }
  }

  @override
  Stream<IdentitySession> get identityChanges async* {
    yield _snapshot();
    yield* _controller.stream;
  }

  IdentitySession _snapshot() => IdentitySession(
    account: _session,
    memberships: List.unmodifiable(
      _session == null
          ? const []
          : (_membershipsByUser[_session!.id] ?? const []),
    ),
    selectedEnvironment: _selected,
  );

  void _emit() {
    if (!_controller.isClosed) _controller.add(_snapshot());
  }

  @override
  Future<StoreResult> signInLocal({
    required String name,
    required UserRole role,
    String? assignedVehicleId,
  }) async {
    return const StoreResult.error(
      'Perfis fictícios não são permitidos neste repositório.',
    );
  }

  @override
  Future<StoreResult> signUp({
    required String fullName,
    required String email,
    required String password,
  }) async {
    final name = fullName.trim();
    final mail = email.trim().toLowerCase();
    if (name.isEmpty) {
      return const StoreResult.error('Informe o nome completo.');
    }
    if (!_validEmail(mail)) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    if (password.length < 6) {
      return const StoreResult.error(
        'A senha deve ter pelo menos 6 caracteres.',
      );
    }
    if (_accountsByEmail.containsKey(mail)) {
      return const StoreResult.error('Já existe uma conta com este e-mail.');
    }
    final id = 'user-${_random.nextInt(1 << 30)}';
    final account = AuthAccount(id: id, fullName: name, email: mail);
    _accountsByEmail[mail] = _StoredAccount(
      account: account,
      password: password,
    );
    _accountsById[id] = account;
    _membershipsByUser[id] = [];
    // Cadastro NÃO autentica automaticamente se quisermos simular confirmação:
    // aqui autenticamos com sessão válida (equivalente a confirmação desabilitada).
    _session = account;
    _selected = null;
    _emit();
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final mail = email.trim().toLowerCase();
    final stored = _accountsByEmail[mail];
    if (stored == null || stored.password != password) {
      return const StoreResult.error('E-mail ou senha inválidos.');
    }
    _session = stored.account;
    final list = _membershipsByUser[_session!.id] ?? const [];
    _selected = list.length == 1 ? list.first : null;
    _emit();
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> signInWithGoogle() async {
    return const StoreResult.error(
      'Google OAuth não está disponível no repositório em memória.',
    );
  }

  @override
  Future<StoreResult> requestPasswordReset({required String email}) async {
    final mail = email.trim().toLowerCase();
    if (!_validEmail(mail)) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    return const StoreResult.ok(
      'Se o e-mail estiver cadastrado, enviaremos instruções de recuperação.',
    );
  }

  @override
  Future<List<EnvironmentMembership>> listMyEnvironments() async {
    final id = _session?.id;
    if (id == null) return const [];
    return List.unmodifiable(_membershipsByUser[id] ?? const []);
  }

  @override
  Future<StoreResult> createEnvironment({
    required String name,
    required String city,
    required String state,
    String? code,
  }) async {
    final session = _session;
    if (session == null) {
      return const StoreResult.error('Faça login antes de criar o ambiente.');
    }
    final trimmedName = name.trim();
    final trimmedCity = city.trim();
    final trimmedState = state.trim();
    if (trimmedName.isEmpty) {
      return const StoreResult.error('Informe o nome do ambiente SCT.');
    }
    if (trimmedCity.isEmpty) {
      return const StoreResult.error('Informe a cidade.');
    }
    if (trimmedState.isEmpty) {
      return const StoreResult.error('Informe o estado (UF).');
    }

    // Simula advisory lock + checagem atômica
    if (_lockedUsers.contains(session.id)) {
      return const StoreResult.error(
        'Já existe uma criação de ambiente em andamento para esta conta.',
      );
    }
    _lockedUsers.add(session.id);
    try {
      final existing = _membershipsByUser[session.id] ?? [];
      if (existing.any((m) => m.isActive)) {
        return const StoreResult.error(
          'Esta conta já está associada a um ambiente SCT. '
          'Não é possível criar outro ambiente nesta etapa.',
        );
      }

      // Papel ADMIN vem apenas da sessão — parâmetros de role do cliente são ignorados.
      final membership = EnvironmentMembership(
        environmentId: 'env-${_random.nextInt(1 << 30)}',
        name: trimmedName,
        code: code?.trim().isEmpty == true ? null : code?.trim(),
        city: trimmedCity,
        state: trimmedState.toUpperCase(),
        role: EnvironmentRole.admin,
        status: 'ACTIVE',
      );
      _membershipsByUser[session.id] = [membership];
      _selected = membership;
      _emit();
      return StoreResult.ok(membership.environmentId);
    } finally {
      _lockedUsers.remove(session.id);
    }
  }

  /// Tentativa maliciosa: cliente tenta forçar ADMIN em outro userId.
  /// Sempre ignora e retorna erro — espelha a RPC que usa só auth.uid().
  Future<StoreResult> createEnvironmentForcingAdminUserId(String otherUserId) {
    return Future.value(
      const StoreResult.error(
        'Sem permissão. O Administrador é atribuído somente à sessão autenticada.',
      ),
    );
  }

  /// Ingresso via convite: sempre MEMBER, nunca ADMIN/COORDINATOR.
  Future<StoreResult> joinEnvironmentAsMember({
    required String environmentId,
    required String name,
    required String city,
    required String state,
  }) async {
    final session = _session;
    if (session == null) {
      return const StoreResult.error('Faça login para aceitar o convite.');
    }
    final list = List<EnvironmentMembership>.from(
      _membershipsByUser[session.id] ?? const [],
    );
    final existingIndex = list.indexWhere(
      (m) => m.environmentId == environmentId,
    );
    if (existingIndex >= 0) {
      final current = list[existingIndex];
      // Não faz downgrade de ADMIN/COORDINATOR; não promove MEMBER.
      final preserved = switch (current.role) {
        EnvironmentRole.admin => EnvironmentRole.admin,
        EnvironmentRole.coordinator => EnvironmentRole.coordinator,
        EnvironmentRole.captain => EnvironmentRole.captain,
        EnvironmentRole.member => EnvironmentRole.member,
      };
      list[existingIndex] = EnvironmentMembership(
        environmentId: environmentId,
        name: current.name.isEmpty ? name : current.name,
        code: current.code,
        city: current.city.isEmpty ? city : current.city,
        state: current.state.isEmpty ? state : current.state,
        role: preserved,
        status: 'ACTIVE',
      );
    } else {
      list.add(
        EnvironmentMembership(
          environmentId: environmentId,
          name: name,
          city: city,
          state: state,
          role: EnvironmentRole.member,
          status: 'ACTIVE',
        ),
      );
    }
    _membershipsByUser[session.id] = list;
    _selected = list.firstWhere((m) => m.environmentId == environmentId);
    _emit();
    return StoreResult.ok(environmentId);
  }

  /// Tentativa de auto-promoção após convite — deve falhar.
  Future<StoreResult> trySelfPromoteToAdmin() async {
    return const StoreResult.error(
      'Sem permissão. O papel de Administrador não pode ser autoatribuído.',
    );
  }

  @override
  Future<StoreResult> selectEnvironment(String environmentId) async {
    final session = _session;
    if (session == null) {
      return const StoreResult.error('Sessão necessária.');
    }
    final list = _membershipsByUser[session.id] ?? const [];
    for (final m in list) {
      if (m.environmentId == environmentId && m.isActive) {
        _selected = m;
        _emit();
        return const StoreResult.ok();
      }
    }
    return const StoreResult.error('Ambiente não encontrado para esta conta.');
  }

  @override
  Future<void> signOut() async {
    _session = null;
    _selected = null;
    _emit();
  }

  @override
  Future<IdentitySession> restoreSession() async {
    _emit();
    return _snapshot();
  }

  bool _validEmail(String email) => email.contains('@') && email.contains('.');
}

class _StoredAccount {
  final AuthAccount account;
  final String password;
  const _StoredAccount({required this.account, required this.password});
}
