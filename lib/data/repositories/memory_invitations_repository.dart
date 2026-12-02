import 'dart:convert';
import 'dart:math';

import '../../domain/identity_models.dart';
import '../../domain/models.dart';
import '../../domain/repositories/invitations_repository.dart';
import 'memory_auth_repository.dart';

/// Repositório em memória espelhando as regras da migration Etapa B.
class MemoryInvitationsRepository implements InvitationsRepository {
  MemoryInvitationsRepository(this._auth, {Random? random})
    : _random = random ?? Random(7);

  final MemoryAuthRepository _auth;
  final Random _random;
  final List<_StoredInvite> _invites = [];
  final Set<String> _acceptLocks = {};

  /// Expõe hash armazenado (somente testes).
  String? debugTokenHashFor(String invitationId) {
    for (final i in _invites) {
      if (i.id == invitationId) return i.tokenHash;
    }
    return null;
  }

  /// Expõe se algum event_staff foi criado (deve permanecer false).
  bool get debugCreatedEventStaff => false;

  /// Força expiração (somente testes).
  void debugExpire(String invitationId) {
    final idx = _invites.indexWhere((i) => i.id == invitationId);
    if (idx < 0) return;
    _invites[idx] = _invites[idx].copyWith(
      status: EnvironmentInvitationStatus.expired,
    );
  }

  /// Simula armazenamento de hash (nunca o token em claro).
  static String hashToken(String token) {
    final digest = utf8.encode('sct-invite-sha256:${token.trim()}');
    return base64Url.encode(digest);
  }

  String _newToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String _newId() => 'inv-${_random.nextInt(1 << 30)}';

  @override
  Future<StoreResult> createEnvironmentInvitation({
    required String environmentId,
    required String email,
    int expiresInDays = 7,
    String? eventId,
  }) async {
    final account = _auth.currentAccount;
    final membership = _auth.currentEnvironment;
    if (account == null) {
      return const StoreResult.error('Faça login para criar convites.');
    }
    if (membership == null ||
        membership.environmentId != environmentId ||
        !membership.isAdmin) {
      return const StoreResult.error(
        'Somente o Administrador do ambiente pode criar convites.',
      );
    }
    final mail = email.trim().toLowerCase();
    if (!mail.contains('@') || !mail.contains('.')) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    final days = expiresInDays.clamp(1, 30);
    // Revoga pendentes anteriores do mesmo e-mail/ambiente
    for (var i = 0; i < _invites.length; i++) {
      final inv = _invites[i];
      if (inv.email == mail &&
          inv.environmentId == environmentId &&
          inv.status == EnvironmentInvitationStatus.pending &&
          ((eventId == null && inv.eventId == null) ||
              (eventId != null && inv.eventId == eventId))) {
        _invites[i] = inv.copyWith(status: EnvironmentInvitationStatus.revoked);
      }
    }
    final token = _newToken();
    final id = _newId();
    final stored = _StoredInvite(
      id: id,
      email: mail,
      environmentId: environmentId,
      eventId: eventId,
      status: EnvironmentInvitationStatus.pending,
      expiresAt: DateTime.now().toUtc().add(Duration(days: days)),
      createdAt: DateTime.now().toUtc(),
      invitedBy: account.id,
      tokenHash: hashToken(token),
    );
    _invites.add(stored);
    // Mesmo formato one-shot do repositório Supabase: id|token|expires|email
    return StoreResult.ok(
      '$id|$token|${stored.expiresAt.toIso8601String()}|$mail',
    );
  }

  @override
  Future<List<EnvironmentInvitation>> listEnvironmentInvitations(
    String environmentId,
  ) async {
    final membership = _auth.currentEnvironment;
    if (membership == null ||
        membership.environmentId != environmentId ||
        !membership.isAdmin) {
      throw StateError('PERMISSION_DENIED');
    }
    final now = DateTime.now().toUtc();
    for (var i = 0; i < _invites.length; i++) {
      final inv = _invites[i];
      if (inv.environmentId == environmentId &&
          inv.status == EnvironmentInvitationStatus.pending &&
          inv.expiresAt.isBefore(now)) {
        _invites[i] = inv.copyWith(status: EnvironmentInvitationStatus.expired);
      }
    }
    return _invites
        .where((i) => i.environmentId == environmentId)
        .map((i) => i.toPublic())
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  @override
  Future<StoreResult> revokeEnvironmentInvitation(String invitationId) async {
    final idx = _invites.indexWhere((i) => i.id == invitationId);
    if (idx < 0) return const StoreResult.error('Convite não encontrado.');
    final inv = _invites[idx];
    final membership = _auth.currentEnvironment;
    if (membership == null ||
        membership.environmentId != inv.environmentId ||
        !membership.isAdmin) {
      return const StoreResult.error(
        'Sem permissão para revogar este convite.',
      );
    }
    if (inv.status != EnvironmentInvitationStatus.pending) {
      return const StoreResult.error(
        'Somente convites pendentes podem ser revogados.',
      );
    }
    _invites[idx] = inv.copyWith(status: EnvironmentInvitationStatus.revoked);
    return const StoreResult.ok();
  }

  @override
  Future<StoreResult> rotateEnvironmentInvitationToken(
    String invitationId,
  ) async {
    final idx = _invites.indexWhere((i) => i.id == invitationId);
    if (idx < 0) return const StoreResult.error('Convite não encontrado.');
    final inv = _invites[idx];
    final membership = _auth.currentEnvironment;
    if (membership == null ||
        membership.environmentId != inv.environmentId ||
        !membership.isAdmin) {
      return const StoreResult.error('Sem permissão.');
    }
    if (inv.status != EnvironmentInvitationStatus.pending) {
      return const StoreResult.error('Somente convites pendentes.');
    }
    if (inv.expiresAt.isBefore(DateTime.now().toUtc())) {
      _invites[idx] = inv.copyWith(status: EnvironmentInvitationStatus.expired);
      return const StoreResult.error('Convite expirado.');
    }
    final token = _newToken();
    _invites[idx] = inv.copyWith(tokenHash: hashToken(token));
    return StoreResult.ok(
      '$invitationId|$token|${inv.expiresAt.toIso8601String()}|${inv.email}',
    );
  }

  @override
  Future<StoreResult> acceptEnvironmentInvitation({
    required String invitationId,
    required String token,
  }) async {
    final account = _auth.currentAccount;
    if (account == null) {
      return const StoreResult.error('Faça login para aceitar o convite.');
    }
    if (_acceptLocks.contains(invitationId)) {
      return const StoreResult.error('Este convite já foi utilizado.');
    }
    _acceptLocks.add(invitationId);
    try {
      final idx = _invites.indexWhere((i) => i.id == invitationId);
      if (idx < 0) return const StoreResult.error('Convite inválido.');
      final inv = _invites[idx];
      if (inv.tokenHash != hashToken(token)) {
        return const StoreResult.error('Convite inválido.');
      }
      if (inv.status == EnvironmentInvitationStatus.accepted) {
        return const StoreResult.error('Este convite já foi utilizado.');
      }
      if (inv.status == EnvironmentInvitationStatus.revoked) {
        return const StoreResult.error('Este convite foi revogado.');
      }
      if (inv.status == EnvironmentInvitationStatus.expired ||
          inv.expiresAt.isBefore(DateTime.now().toUtc())) {
        _invites[idx] = inv.copyWith(
          status: EnvironmentInvitationStatus.expired,
        );
        return const StoreResult.error('Este convite expirou.');
      }
      if (account.email.trim().toLowerCase() != inv.email) {
        return const StoreResult.error(
          'Esta conta não corresponde ao convite. Entre com o e-mail convidado.',
        );
      }

      // Associação MEMBER — sem ADMIN, sem event_staff.
      final join = await _auth.joinEnvironmentAsMember(
        environmentId: inv.environmentId,
        name: 'Ambiente convidado',
        city: '—',
        state: 'BR',
      );
      if (!join.ok) return join;

      _invites[idx] = inv.copyWith(
        status: EnvironmentInvitationStatus.accepted,
        acceptedAt: DateTime.now().toUtc(),
      );
      return StoreResult.ok(inv.environmentId);
    } finally {
      _acceptLocks.remove(invitationId);
    }
  }

  @override
  Future<InvitePeekInfo?> peekEnvironmentInvitation({
    required String invitationId,
    required String token,
  }) async {
    final idx = _invites.indexWhere((i) => i.id == invitationId);
    if (idx < 0) return null;
    final inv = _invites[idx];
    if (inv.tokenHash != hashToken(token)) return null;
    var status = inv.status;
    if (status == EnvironmentInvitationStatus.pending &&
        inv.expiresAt.isBefore(DateTime.now().toUtc())) {
      status = EnvironmentInvitationStatus.expired;
      _invites[idx] = inv.copyWith(status: status);
    }
    final at = inv.email.indexOf('@');
    final hint = at > 1
        ? '${inv.email[0]}***${inv.email.substring(at)}'
        : '***';
    return InvitePeekInfo(
      invitationId: inv.id,
      status: status.name.toUpperCase(),
      environmentName: 'Ambiente convidado',
      environmentId: inv.environmentId,
      expiresAt: inv.expiresAt,
      emailHint: hint,
    );
  }
}

class _StoredInvite {
  final String id;
  final String email;
  final String environmentId;
  final String? eventId;
  final EnvironmentInvitationStatus status;
  final DateTime expiresAt;
  final DateTime createdAt;
  final DateTime? acceptedAt;
  final String? invitedBy;
  final String tokenHash;

  const _StoredInvite({
    required this.id,
    required this.email,
    required this.environmentId,
    this.eventId,
    required this.status,
    required this.expiresAt,
    required this.createdAt,
    this.acceptedAt,
    this.invitedBy,
    required this.tokenHash,
  });

  _StoredInvite copyWith({
    EnvironmentInvitationStatus? status,
    DateTime? acceptedAt,
    String? tokenHash,
  }) {
    return _StoredInvite(
      id: id,
      email: email,
      environmentId: environmentId,
      eventId: eventId,
      status: status ?? this.status,
      expiresAt: expiresAt,
      createdAt: createdAt,
      acceptedAt: acceptedAt ?? this.acceptedAt,
      invitedBy: invitedBy,
      tokenHash: tokenHash ?? this.tokenHash,
    );
  }

  EnvironmentInvitation toPublic() => EnvironmentInvitation(
    id: id,
    email: email,
    environmentId: environmentId,
    eventId: eventId,
    status: status,
    expiresAt: expiresAt,
    createdAt: createdAt,
    acceptedAt: acceptedAt,
    invitedBy: invitedBy,
  );
}
