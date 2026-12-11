import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';
// AuthState / LaunchMode / OAuthProvider vêm do pacote supabase_flutter.

import '../../core/config/auth_redirect.dart';
import '../../core/config/beta_in_app_only.dart';
import '../../domain/identity_models.dart';
import '../../domain/models.dart';
import '../../domain/repositories/auth_repository.dart';
import 'supabase_error_mapper.dart';
import 'supabase_realtime.dart';
import '../device_revocation_journal.dart';

class SupabaseAuthRepository implements AuthRepository {
  SupabaseAuthRepository(this._client);

  final SupabaseClient _client;

  AuthAccount? _account;
  EnvironmentMembership? _selected;
  List<EnvironmentMembership> _memberships = const [];
  final _identityController = StreamController<IdentitySession>.broadcast();
  StreamSubscription<AuthState>? _authSub;
  bool _listening = false;
  bool _signingOut = false;
  int _identityGeneration = 0;
  Object? _identityStamp;

  bool _isCurrent(Session session, int generation) =>
      !_signingOut && generation == _identityGeneration &&
      _client.auth.currentSession?.accessToken == session.accessToken;

  void _clearIdentity() {
    _identityGeneration++;
    _account = null;
    _identityStamp = null;
    _memberships = const [];
    _selected = null;
    _emit();
  }

  @override
  AppUser? get currentUser {
    final account = _account;
    if (account == null) return null;
    // Ponte mínima para UI operacional local: não concede papel de evento remoto.
    // Admin do ambiente entra no painel local como coordenador apenas para
    // continuidade operacional neste dispositivo até a matriz de permissões.
    final role = _selected?.isAdmin == true
        ? UserRole.coordinator
        : UserRole.captainHelper;
    return AppUser(
      id: account.id,
      name: account.fullName,
      email: account.email,
      role: role,
    );
  }

  @override
  AuthAccount? get currentAccount => _account;

  @override
  EnvironmentMembership? get currentEnvironment => _selected;

  @override
  bool get supportsRemotePasswordAuth => true;

  @override
  bool get supportsGoogleAuth => true;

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
    yield* _identityController.stream;
  }

  IdentitySession _snapshot() => IdentitySession(
    account: _account,
    authSessionStamp: _account == null ? null : _identityStamp,
    memberships: List.unmodifiable(_memberships),
    selectedEnvironment: _selected,
  );

  void _emit() {
    if (!_identityController.isClosed) {
      _identityController.add(_snapshot());
    }
  }

  @override
  Future<StoreResult> signInLocal({
    required String name,
    required UserRole role,
    String? assignedVehicleId,
  }) async {
    return const StoreResult.error(
      'O modo autenticado exige e-mail e senha da conta real. '
      'Não utilize perfis fictícios no backend remoto.',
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
    if (!_isValidEmail(mail)) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    if (password.length < 6) {
      return const StoreResult.error(
        'A senha deve ter pelo menos 6 caracteres.',
      );
    }
    try {
      final response = await _client.auth.signUp(
        email: mail,
        password: password,
        data: {'full_name': name},
      );
      final user = response.user;
      if (user == null) {
        return const StoreResult.error('Não foi possível criar a conta.');
      }
      // Sem sessão: confirmação de e-mail pendente (conforme projeto Supabase).
      if (response.session == null) {
        return const StoreResult.ok(
          'Conta criada. Verifique seu e-mail para confirmar o cadastro antes de entrar.',
        );
      }
      await _hydrateFromSession(response.session!);
      return const StoreResult.ok();
    } on AuthException catch (e) {
      return StoreResult.error(_mapAuthMessage(e.message));
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final mail = email.trim().toLowerCase();
    if (!_isValidEmail(mail)) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    if (password.isEmpty) {
      return const StoreResult.error('Informe a senha.');
    }
    try {
      final response = await _client.auth.signInWithPassword(
        email: mail,
        password: password,
      );
      if (response.session == null || response.user == null) {
        return const StoreResult.error('Não foi possível autenticar.');
      }
      await _hydrateFromSession(response.session!);
      return const StoreResult.ok();
    } on AuthException catch (e) {
      return StoreResult.error(_mapAuthMessage(e.message));
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> signInWithGoogle() async {
    try {
      final redirect = resolveAuthRedirectUrl();
      final started = await _client.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: redirect,
        authScreenLaunchMode: LaunchMode.externalApplication,
      );
      if (!started) {
        return const StoreResult.error(
          'Não foi possível iniciar o login com Google. '
          'Verifique a configuração OAuth no Supabase e no Google Cloud.',
        );
      }
      // O retorno ocorre via deep link / redirect; a sessão será hidratada
      // pelo listener onAuthStateChange / restoreSession.
      return const StoreResult.ok(
        'Redirecionando para o Google. Conclua a autenticação na janela aberta.',
      );
    } on AuthException catch (e) {
      return StoreResult.error(_mapAuthMessage(e.message));
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<StoreResult> requestPasswordReset({required String email}) async {
    final mail = email.trim().toLowerCase();
    if (!_isValidEmail(mail)) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    try {
      await _client.auth.resetPasswordForEmail(
        mail,
        redirectTo: resolveAuthRedirectUrl(),
      );
      return const StoreResult.ok(
        'Se o e-mail estiver cadastrado, enviaremos instruções de recuperação.',
      );
    } on AuthException catch (e) {
      return StoreResult.error(_mapAuthMessage(e.message));
    } catch (e) {
      return mapSupabaseError(e);
    }
  }

  @override
  Future<List<EnvironmentMembership>> listMyEnvironments() async {
    final session = _client.auth.currentSession;
    final generation = _identityGeneration;
    if (session == null || _signingOut) return const [];
    final memberships = await _readMemberships();
    if (!_isCurrent(session, generation)) {
      throw StateError('Sessão alterada durante a consulta de ambientes.');
    }
    // Permission polling must not mutate another session's identity cache.
    return List.unmodifiable(memberships);
  }

  @override
  Future<StoreResult> createEnvironment({
    required String name,
    required String city,
    required String state,
    String? code,
  }) async {
    final session = _client.auth.currentSession;
    final generation = _identityGeneration;
    if (session == null || _signingOut) {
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
    try {
      await _client.rpc('ensure_profile_exists');
      if (!_isCurrent(session, generation)) {
        return const StoreResult.error('Sessão alterada.');
      }
      final raw = await _client.rpc(
        'create_sct_environment',
        params: {
          'p_name': trimmedName,
          'p_city': trimmedCity,
          'p_state': trimmedState,
          'p_code': code?.trim().isEmpty == true ? null : code?.trim(),
        },
      );
      if (!_isCurrent(session, generation)) {
        return const StoreResult.error('Sessão alterada.');
      }
      final map = Map<String, dynamic>.from(raw as Map);
      final membership = EnvironmentMembership(
        environmentId: '${map['environment_id'] ?? map['congregation_id']}',
        name: '${map['name'] ?? trimmedName}',
        code: map['code'] as String?,
        city: '${map['city'] ?? trimmedCity}',
        state: '${map['state'] ?? trimmedState}',
        role: EnvironmentRoleLabel.fromSql(map['member_role'] ?? 'ADMIN'),
        status: '${map['status'] ?? 'ACTIVE'}',
      );
      _memberships = [membership];
      _selected = membership;
      _emit();
      return StoreResult.ok(membership.environmentId);
    } on AuthException catch (e) {
      return StoreResult.error(_mapAuthMessage(e.message));
    } catch (e) {
      return _mapEnvironmentError(e);
    }
  }

  @override
  Future<StoreResult> selectEnvironment(String environmentId) async {
    final session = _client.auth.currentSession;
    if (session == null || _signingOut) {
      return const StoreResult.error('Sessão autenticada necessária.');
    }
    final generation = ++_identityGeneration;
    final memberships = await _readMemberships();
    if (!_isCurrent(session, generation)) {
      return const StoreResult.error('Sessão alterada.');
    }
    EnvironmentMembership? match;
    for (final m in memberships) {
      if (m.environmentId == environmentId && m.isActive) {
        match = m;
        break;
      }
    }
    if (match == null) {
      return const StoreResult.error(
        'Ambiente não encontrado para esta conta.',
      );
    }
    final previous = _selected?.environmentId;
    if (previous != null && previous != environmentId) {
      // Best effort: no raw token/error logging. The old client scope is
      // already retired by the identity controller; the next open also
      // retires the server generation. Do not block existing auth flows.
      // Capture a server fence before sending cleanup; an older cleanup
      // cannot retire a later A-B-A selection.
      try {
        final status = await _client.rpc('notification_device_context_status')
            .timeout(const Duration(seconds: 3));
        if (_isCurrent(session, generation) && status is Map &&
            status['congregation_id'] == previous) {
          await _releaseDeviceContext('clear_secure_notification_device_context', {
            'p_congregation_id': previous, 'p_generation': status['generation'],
            'p_revision': status['revision'],
          }, session);
        }
      } catch (_) {
        // No fallback to the unfenced cleanup. Local lease already retired.
      }
      if (!_isCurrent(session, generation)) {
        return const StoreResult.error('Sessão alterada.');
      }
    }
    _memberships = memberships;
    _selected = match;
    _emit();
    return const StoreResult.ok();
  }

  Future<void> _releaseDeviceContext(String name, Map<String,dynamic> params,
      Session session) async {
    if (SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) !=
        SupabaseRealtimeHub.sessionStamp(session)) return;
    try {
      await _client.rpc(name, params: params).timeout(const Duration(seconds: 3));
    } catch (_) {
      // Logout must proceed even offline or against a pre-R3.5 database.
      // The server session check, expiry and membership guard remain mandatory.
    }
  }

  @override
  Future<void> signOut() async {
    final session = _client.auth.currentSession;
    _signingOut = true;
    _clearIdentity();
    try {
      if (session != null && !BetaInAppOnly.pushSuspended) {
        // Beta in-app-only never registers Push devices; skip journal retire
        // and remote close to avoid unnecessary closed device links.
        await DeviceRevocationJournal.instance.retire(SupabaseRealtimeHub.sessionStamp(session));
        await _releaseDeviceContext('close_notification_device_session', {}, session);
      }
      if (session == null || SupabaseRealtimeHub.sessionStamp(_client.auth.currentSession) == SupabaseRealtimeHub.sessionStamp(session)) {
        await _client.auth.signOut();
      }
    } finally {
      _signingOut = false;
    }
  }

  @override
  Future<IdentitySession> restoreSession() async {
    final session = _client.auth.currentSession;
    if (session == null || _signingOut) {
      _clearIdentity();
      return _snapshot();
    }
    await _hydrateFromSession(session);
    return _snapshot();
  }

  /// Escuta mudanças de sessão (OAuth / refresh / logout externo).
  void bindAuthStateListener() {
    if (_listening) return;
    _listening = true;
    _authSub = _client.auth.onAuthStateChange.listen((data) async {
      final session = data.session;
      if (session == null) {
        _clearIdentity();
        return;
      }
      if (!_signingOut) await _hydrateFromSession(session);
    });
  }

  void dispose() {
    _identityGeneration++;
    _authSub?.cancel();
    _identityController.close();
  }

  Future<void> _hydrateFromSession(Session session) async {
    if (_signingOut || _client.auth.currentSession?.accessToken != session.accessToken) return;
    final user = session.user;
    final stamp = SupabaseRealtimeHub.sessionStamp(session);
    if (_identityStamp != stamp) {
      _clearIdentity();
      _identityStamp = stamp;
    }
    final generation = ++_identityGeneration;
    try {
      await _client.rpc('ensure_profile_exists');
    } catch (_) {
      // Perfil pode ser criado pelo trigger; falha aqui não bloqueia a sessão.
    }
    if (!_isCurrent(session, generation)) return;

    // Preserve R1.1's initial hydration request and its cancellation fence.
    // Reconcile only a known session UUID, before publishing restored identity.
    // Never use another account/session's JWT for the retired binding.
    if (DeviceRevocationJournal.keyForStamp(stamp) != null) {
      final retired = await DeviceRevocationJournal.instance.isRetired(
        stamp, failClosed: false,
      );
      if (!_isCurrent(session, generation)) return;
      if (retired) {
        await _releaseDeviceContext('close_notification_device_session', {}, session);
        if (!_isCurrent(session, generation)) return;
      }
    }

    String fullName = '';
    String email = user.email ?? '';
    try {
      final profile = await _client
          .from('profiles')
          .select('full_name, email')
          .eq('id', user.id)
          .maybeSingle();
      if (profile != null) {
        fullName = '${profile['full_name'] ?? ''}';
        final profileEmail = '${profile['email'] ?? ''}';
        if (profileEmail.isNotEmpty) email = profileEmail;
      }
    } catch (_) {}
    if (!_isCurrent(session, generation)) return;

    if (fullName.trim().isEmpty) {
      final meta = user.userMetadata ?? {};
      fullName = '${meta['full_name'] ?? meta['name'] ?? ''}'.trim().isEmpty
          ? (email.isEmpty ? 'Usuário' : email.split('@').first)
          : '${meta['full_name'] ?? meta['name']}'.trim();
    }

    final memberships = await _readMemberships();
    if (!_isCurrent(session, generation)) return;
    _memberships = memberships;
    _account = AuthAccount(
      id: user.id,
      fullName: fullName,
      email: email,
      emailConfirmed:
          user.emailConfirmedAt != null || session.accessToken.isNotEmpty,
    );
    if (_selected == null && _memberships.length == 1) {
      _selected = _memberships.first;
    } else if (_selected != null) {
      final id = _selected!.environmentId;
      _selected = null;
      for (final m in _memberships) {
        if (m.environmentId == id) {
          _selected = m;
          break;
        }
      }
    }
    _emit();
  }

  Future<List<EnvironmentMembership>> _readMemberships() async {
    if (_client.auth.currentUser == null) return const [];
    try {
      final rows = await _client.rpc('get_my_congregations');
      final list = <EnvironmentMembership>[];
      if (rows is List) {
        for (final row in rows) {
          if (row is Map) {
            list.add(
              EnvironmentMembership.fromJson(Map<String, dynamic>.from(row)),
            );
          }
        }
      }
      return list;
    } catch (_) {
      return const [];
    }
  }

  StoreResult _mapEnvironmentError(Object error) {
    final text = error.toString();
    const codes = <String, String>{
      'PERMISSION_DENIED': 'Sem permissão para criar o ambiente.',
      'ENVIRONMENT_ALREADY_ASSOCIATED':
          'Esta conta já está associada a um ambiente SCT. '
          'Não é possível criar outro ambiente nesta etapa.',
      'INVALID_ENVIRONMENT_NAME': 'Informe o nome do ambiente SCT.',
      'INVALID_ENVIRONMENT_CITY': 'Informe a cidade.',
      'INVALID_ENVIRONMENT_STATE': 'Informe o estado (UF).',
    };
    for (final entry in codes.entries) {
      if (text.contains(entry.key)) {
        return StoreResult.error(entry.value);
      }
    }
    return mapSupabaseError(error);
  }

  String _mapAuthMessage(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('invalid login') ||
        lower.contains('invalid credentials')) {
      return 'E-mail ou senha inválidos.';
    }
    if (lower.contains('email not confirmed')) {
      return 'Confirme seu e-mail antes de entrar.';
    }
    if (lower.contains('user already registered') ||
        lower.contains('already been registered')) {
      return 'Já existe uma conta com este e-mail.';
    }
    if (lower.contains('network') || lower.contains('failed host lookup')) {
      return 'Conexão indisponível. Verifique a internet e tente novamente.';
    }
    if (message.trim().isEmpty) {
      return 'Falha de autenticação.';
    }
    return message;
  }

  bool _isValidEmail(String email) {
    return email.contains('@') && email.contains('.');
  }
}
