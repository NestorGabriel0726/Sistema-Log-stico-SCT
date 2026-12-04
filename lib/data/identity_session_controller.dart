import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/identity_models.dart';
import '../domain/models.dart';
import '../domain/repositories/auth_repository.dart';
import '../domain/repositories/invitations_repository.dart';
import 'local_app_store.dart';
import 'repositories/supabase_invitations_repository.dart';

/// Controla a sessão de identidade remota, convites e a ponte opcional com o
/// [LocalAppStore] para o painel operacional local (ainda sem sync remoto).
class IdentitySessionController extends ChangeNotifier {
  IdentitySessionController({
    required AuthRepository authRepository,
    required InvitationsRepository invitationsRepository,
    required LocalAppStore localStore,
  }) : _auth = authRepository,
       _invites = invitationsRepository,
       _store = localStore;

  static const _prefsInviteId = 'sct_pending_invite_id';
  static const _prefsInviteToken = 'sct_pending_invite_token';

  final AuthRepository _auth;
  final InvitationsRepository _invites;
  final LocalAppStore _store;

  IdentitySession _session = const IdentitySession(restoring: true);
  StreamSubscription<IdentitySession>? _sub;
  String? _lastError;
  String? _lastInviteLink;
  int _sessionGeneration = 0;
  bool _signingOut = false;
  bool _disposed = false;
  int _environmentGeneration = 0;
  bool _selectingEnvironment = false;
  int _environmentSelectionRequest = 0;

  int get environmentGeneration => _environmentGeneration;
  bool get selectingEnvironment => _selectingEnvironment || _disposed || _signingOut;

  void _setSession(IdentitySession next) {
    Object boundary(IdentitySession s) => (
      s.account?.id, s.authSessionStamp, s.selectedEnvironment?.environmentId,
      s.selectedEnvironment?.isActive, s.restoring,
      s.selectedEnvironment != null && s.memberships.any((m) =>
          m.environmentId == s.selectedEnvironment!.environmentId && m.isActive),
    );
    if (boundary(_session) != boundary(next)) {
      _environmentGeneration++;
      _lastInviteLink = null;
    }
    _session = next;
  }

  IdentitySession get session => _session;
  String? get lastError => _lastError;
  String? get lastInviteLink => _lastInviteLink;
  AuthAccount? get account => _session.account;
  PendingInviteContext? get pendingInvite => _session.pendingInvite;
  EnvironmentMembership? get environment =>
      _session.selectedEnvironment ??
      (_session.memberships.isEmpty ? null : _session.memberships.first);

  Future<void> start() async {
    final generation = ++_sessionGeneration;
    _setSession(const IdentitySession(restoring: true));
    notifyListeners();
    final pending = await _loadPendingInvite();
    if (_disposed) return;
    if (generation == _sessionGeneration && !_signingOut) {
      try {
        final restored = await _auth.restoreSession();
        if (!_disposed && generation == _sessionGeneration && !_signingOut) {
          _setSession(restored.copyWith(restoring: false, pendingInvite: pending));
          notifyListeners();
        }
      } catch (e) {
        if (!_disposed && generation == _sessionGeneration && !_signingOut) {
          _lastError = e.toString();
          _setSession(IdentitySession(restoring: false, pendingInvite: pending));
          notifyListeners();
        }
      }
    }
    if (_disposed) return;
    await _sub?.cancel();
    if (_disposed) return;
    _sub = _auth.identityChanges.listen((value) {
      if (_disposed || _signingOut) return;
      _sessionGeneration++;
      _setSession(value.copyWith(
        restoring: false,
        pendingInvite: _session.pendingInvite,
      ));
      notifyListeners();
    });
  }

  Future<void> setPendingInvite(PendingInviteContext? context) async {
    _session = _session.copyWith(
      pendingInvite: context,
      clearPendingInvite: context == null,
    );
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (context == null || !context.isValid) {
      await prefs.remove(_prefsInviteId);
      await prefs.remove(_prefsInviteToken);
      return;
    }
    await prefs.setString(_prefsInviteId, context.invitationId);
    await prefs.setString(_prefsInviteToken, context.token);
  }

  Future<PendingInviteContext?> _loadPendingInvite() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(_prefsInviteId);
    final token = prefs.getString(_prefsInviteToken);
    if (id == null || token == null) return null;
    final ctx = PendingInviteContext(invitationId: id, token: token);
    return ctx.isValid ? ctx : null;
  }

  Future<StoreResult> signUp({
    required String fullName,
    required String email,
    required String password,
  }) async {
    _lastError = null;
    final result = await _auth.signUp(
      fullName: fullName,
      email: email,
      password: password,
    );
    if (!result.ok) _lastError = result.message;
    await _syncFromAuth();
    return result;
  }

  Future<StoreResult> signInWithPassword({
    required String email,
    required String password,
  }) async {
    _lastError = null;
    final result = await _auth.signInWithPassword(
      email: email,
      password: password,
    );
    if (!result.ok) _lastError = result.message;
    await _syncFromAuth();
    return result;
  }

  Future<StoreResult> signInWithGoogle() async {
    _lastError = null;
    // Garante persistência do contexto antes do redirect OAuth.
    if (_session.pendingInvite != null) {
      await setPendingInvite(_session.pendingInvite);
    }
    final result = await _auth.signInWithGoogle();
    if (!result.ok) _lastError = result.message;
    return result;
  }

  Future<StoreResult> requestPasswordReset(String email) async {
    _lastError = null;
    final result = await _auth.requestPasswordReset(email: email);
    if (!result.ok) _lastError = result.message;
    return result;
  }

  Future<StoreResult> createEnvironment({
    required String name,
    required String city,
    required String state,
    String? code,
  }) async {
    _lastError = null;
    final result = await _auth.createEnvironment(
      name: name,
      city: city,
      state: state,
      code: code,
    );
    if (!result.ok) _lastError = result.message;
    await _syncFromAuth();
    return result;
  }

  Future<StoreResult> selectEnvironment(String environmentId) async {
    final generation = ++_environmentSelectionRequest;
    _environmentGeneration++;
    _lastInviteLink = null;
    _selectingEnvironment = true;
    notifyListeners();
    try {
      final result = await _auth.selectEnvironment(environmentId);
      if (!_disposed && generation == _environmentSelectionRequest) {
        await _syncFromAuth();
      }
      return result;
    } finally {
      if (!_disposed && generation == _environmentSelectionRequest) {
        _selectingEnvironment = false;
        notifyListeners();
      }
    }
  }

  bool _currentEnvironmentOperation(int generation) =>
      !selectingEnvironment && generation == _environmentGeneration &&
      _session.account != null;

  static const _obsoleteEnvironmentOperation = StoreResult.error('Contexto do ambiente alterado.');

  Future<StoreResult> createInvitation({
    required String email,
    int expiresInDays = 7,
    String? eventId,
  }) async {
    final env = environment;
    if (env == null || !env.isAdmin) {
      return const StoreResult.error(
        'Somente o Administrador do ambiente pode criar convites.',
      );
    }
    final generation = _environmentGeneration;
    if (!_currentEnvironmentOperation(generation)) return _obsoleteEnvironmentOperation;
    final result = await _invites.createEnvironmentInvitation(
      environmentId: env.environmentId,
      email: email,
      expiresInDays: expiresInDays,
      eventId: eventId,
    );
    if (!_currentEnvironmentOperation(generation)) return _obsoleteEnvironmentOperation;
    if (result.ok) {
      final parsed = parseInvitationCreatePayload(result.message);
      if (parsed != null) {
        _lastInviteLink = buildInviteLink(
          invitationId: parsed.invitationId,
          token: parsed.token,
        );
      }
    } else {
      _lastError = result.message;
      _lastInviteLink = null;
    }
    notifyListeners();
    return result;
  }

  Future<List<EnvironmentInvitation>> listInvitations() async {
    final env = environment;
    if (env == null || !env.isAdmin) return const [];
    final generation = _environmentGeneration;
    if (!_currentEnvironmentOperation(generation)) return const [];
    final items = await _invites.listEnvironmentInvitations(env.environmentId);
    return _currentEnvironmentOperation(generation) ? items : const [];
  }

  Future<StoreResult> revokeInvitation(String invitationId) async {
    final generation = _environmentGeneration;
    if (!_currentEnvironmentOperation(generation)) return _obsoleteEnvironmentOperation;
    final result = await _invites.revokeEnvironmentInvitation(invitationId);
    return _currentEnvironmentOperation(generation) ? result : _obsoleteEnvironmentOperation;
  }

  Future<StoreResult> rotateInvitationToken(String invitationId) async {
    final generation = _environmentGeneration;
    if (!_currentEnvironmentOperation(generation)) return _obsoleteEnvironmentOperation;
    final result = await _invites.rotateEnvironmentInvitationToken(
      invitationId,
    );
    if (!_currentEnvironmentOperation(generation)) return _obsoleteEnvironmentOperation;
    if (result.ok) {
      final parsed = parseInvitationCreatePayload(result.message);
      if (parsed != null) {
        _lastInviteLink = buildInviteLink(
          invitationId: parsed.invitationId,
          token: parsed.token,
        );
      }
    }
    notifyListeners();
    return result;
  }

  Future<InvitePeekInfo?> peekInvite({
    required String invitationId,
    required String token,
  }) {
    return _invites.peekEnvironmentInvitation(
      invitationId: invitationId,
      token: token,
    );
  }

  Future<StoreResult> acceptPendingInvite() async {
    final pending = _session.pendingInvite;
    if (pending == null || !pending.isValid) {
      return const StoreResult.error('Nenhum convite pendente nesta sessão.');
    }
    if (_session.account == null) {
      return const StoreResult.error('Faça login para aceitar o convite.');
    }
    final result = await _invites.acceptEnvironmentInvitation(
      invitationId: pending.invitationId,
      token: pending.token,
    );
    if (!result.ok) {
      _lastError = result.message;
      notifyListeners();
      return result;
    }
    await setPendingInvite(null);
    await _syncFromAuth();
    if (result.message.isNotEmpty && result.message != 'OK') {
      await selectEnvironment(result.message);
    }
    return result;
  }

  static String buildInviteLink({
    required String invitationId,
    required String token,
  }) {
    if (kIsWeb) {
      final base = Uri.base.origin;
      return '$base/#/invite?id=$invitationId&token=$token';
    }
    return 'com.projeto_nestor.transport_logistics://invite'
        '?id=$invitationId&token=$token';
  }

  /// Entra no painel operacional **local** deste dispositivo.
  ///
  /// Etapa C: o mapeamento Admin→[UserRole.coordinator] vale somente para os
  /// gates do [LocalAppStore] neste aparelho. Não equivale a tornar o
  /// Administrador um Coordenador remoto nem sincroniza dados operacionais
  /// entre membros. Autorização remota usa [PermissionResolver] /
  /// `is_environment_admin`, independentemente deste bridge.
  StoreResult enterLocalOperations() {
    final account = _session.account;
    final env = environment;
    if (account == null) {
      return const StoreResult.error('Sessão autenticada necessária.');
    }
    if (env == null || !env.isActive) {
      return const StoreResult.error(
        'Crie ou selecione um ambiente SCT antes de continuar.',
      );
    }
    final role = env.isAdmin ? UserRole.coordinator : UserRole.captainHelper;
    _store.signIn(
      name: account.fullName.isEmpty ? account.email : account.fullName,
      role: role,
    );
    return const StoreResult.ok();
  }

  Future<void> signOut() async {
    _sessionGeneration++;
    _environmentGeneration++;
    _environmentSelectionRequest++;
    _lastInviteLink = null;
    _selectingEnvironment = false;
    _signingOut = true;
    final pending = _session.pendingInvite;
    _setSession(IdentitySession(pendingInvite: pending));
    _store.signOut();
    notifyListeners();
    try {
      await _auth.signOut();
    } finally {
      _signingOut = false;
    }
  }

  Future<void> _syncFromAuth() async {
    if (_disposed || _signingOut) return;
    final generation = ++_sessionGeneration;
    final pending = _session.pendingInvite;
    final restored = await _auth.restoreSession();
    if (_disposed || _signingOut || generation != _sessionGeneration) return;
    _setSession(restored.copyWith(restoring: false, pendingInvite: pending));
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionGeneration++;
    _sub?.cancel();
    super.dispose();
  }
}
