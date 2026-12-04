import 'package:flutter/foundation.dart';

/// Papel do usuário no ambiente SCT (`congregation_members.role`).
///
/// Distinto de [UserRole] operacional de evento (coordenador/capitão etc.).
enum EnvironmentRole { admin, coordinator, captain, member }

extension EnvironmentRoleLabel on EnvironmentRole {
  String get label => switch (this) {
    EnvironmentRole.admin => 'Administrador',
    EnvironmentRole.coordinator => 'Coordenador',
    EnvironmentRole.captain => 'Capitão',
    EnvironmentRole.member => 'Membro',
  };

  /// Valor persistido em `congregation_members.role`.
  String get sqlValue => switch (this) {
    EnvironmentRole.admin => 'ADMIN',
    EnvironmentRole.coordinator => 'COORDINATOR',
    EnvironmentRole.captain => 'CAPTAIN',
    EnvironmentRole.member => 'MEMBER',
  };

  static EnvironmentRole fromSql(Object? raw) {
    final value = '${raw ?? ''}'.toUpperCase().trim();
    return switch (value) {
      'ADMIN' => EnvironmentRole.admin,
      'COORDINATOR' => EnvironmentRole.coordinator,
      'CAPTAIN' => EnvironmentRole.captain,
      _ => EnvironmentRole.member,
    };
  }
}

/// Identidade autenticada da conta (não inclui papel operacional de evento).
@immutable
class AuthAccount {
  final String id;
  final String fullName;
  final String email;
  final bool emailConfirmed;

  const AuthAccount({
    required this.id,
    required this.fullName,
    required this.email,
    this.emailConfirmed = true,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'fullName': fullName,
    'email': email,
    'emailConfirmed': emailConfirmed,
  };

  factory AuthAccount.fromJson(Map<String, dynamic> json) => AuthAccount(
    id: json['id'] as String? ?? '',
    fullName: json['fullName'] as String? ?? json['full_name'] as String? ?? '',
    email: json['email'] as String? ?? '',
    emailConfirmed:
        json['emailConfirmed'] as bool? ??
        json['email_confirmed'] as bool? ??
        true,
  );
}

/// Associação conta ↔ ambiente SCT (`congregations` + `congregation_members`).
@immutable
class EnvironmentMembership {
  final String environmentId;
  final String name;
  final String? code;
  final String city;
  final String state;
  final EnvironmentRole role;
  final String status;

  const EnvironmentMembership({
    required this.environmentId,
    required this.name,
    this.code,
    required this.city,
    required this.state,
    required this.role,
    this.status = 'ACTIVE',
  });

  bool get isAdmin => role == EnvironmentRole.admin;

  bool get isActive => status.toUpperCase() == 'ACTIVE';

  Map<String, dynamic> toJson() => {
    'environmentId': environmentId,
    'name': name,
    'code': code,
    'city': city,
    'state': state,
    'role': role.sqlValue,
    'status': status,
  };

  factory EnvironmentMembership.fromJson(Map<String, dynamic> json) {
    return EnvironmentMembership(
      environmentId:
          json['environmentId'] as String? ??
          json['congregation_id'] as String? ??
          json['id'] as String? ??
          '',
      name: json['name'] as String? ?? '',
      code: json['code'] as String?,
      city: json['city'] as String? ?? '',
      state: json['state'] as String? ?? '',
      role: EnvironmentRoleLabel.fromSql(json['role'] ?? json['member_role']),
      status: json['status'] as String? ?? 'ACTIVE',
    );
  }
}

/// Contexto de convite preservado durante login/OAuth (token só em memória /
/// preferências locais temporárias — nunca senha).
@immutable
class PendingInviteContext {
  final String invitationId;
  final String token;

  const PendingInviteContext({required this.invitationId, required this.token});

  bool get isValid =>
      invitationId.trim().isNotEmpty && token.trim().length >= 32;
}

enum EnvironmentInvitationStatus { pending, accepted, expired, revoked }

extension EnvironmentInvitationStatusLabel on EnvironmentInvitationStatus {
  String get label => switch (this) {
    EnvironmentInvitationStatus.pending => 'Pendente',
    EnvironmentInvitationStatus.accepted => 'Aceito',
    EnvironmentInvitationStatus.expired => 'Expirado',
    EnvironmentInvitationStatus.revoked => 'Revogado',
  };

  static EnvironmentInvitationStatus fromSql(Object? raw) {
    final value = '${raw ?? ''}'.toUpperCase().trim();
    return switch (value) {
      'ACCEPTED' => EnvironmentInvitationStatus.accepted,
      'EXPIRED' => EnvironmentInvitationStatus.expired,
      'REVOKED' => EnvironmentInvitationStatus.revoked,
      _ => EnvironmentInvitationStatus.pending,
    };
  }
}

/// Convite de ambiente (sem token secreto).
@immutable
class EnvironmentInvitation {
  final String id;
  final String email;
  final String environmentId;
  final String? eventId;
  final EnvironmentInvitationStatus status;
  final DateTime expiresAt;
  final DateTime createdAt;
  final DateTime? acceptedAt;
  final String? invitedBy;

  /// Presente apenas imediatamente após create/rotate (nunca persistido no app).
  final String? plaintextToken;

  const EnvironmentInvitation({
    required this.id,
    required this.email,
    required this.environmentId,
    this.eventId,
    required this.status,
    required this.expiresAt,
    required this.createdAt,
    this.acceptedAt,
    this.invitedBy,
    this.plaintextToken,
  });

  bool get isPending => status == EnvironmentInvitationStatus.pending;

  factory EnvironmentInvitation.fromJson(Map<String, dynamic> json) {
    return EnvironmentInvitation(
      id: json['invitation_id'] as String? ?? json['id'] as String? ?? '',
      email: json['email'] as String? ?? '',
      environmentId:
          json['congregation_id'] as String? ??
          json['environmentId'] as String? ??
          '',
      eventId: json['event_id'] as String? ?? json['eventId'] as String?,
      status: EnvironmentInvitationStatusLabel.fromSql(json['status']),
      expiresAt:
          DateTime.tryParse('${json['expires_at'] ?? ''}') ?? DateTime.now(),
      createdAt:
          DateTime.tryParse('${json['created_at'] ?? ''}') ?? DateTime.now(),
      acceptedAt: DateTime.tryParse('${json['accepted_at'] ?? ''}'),
      invitedBy: json['invited_by'] as String?,
      plaintextToken: json['token'] as String?,
    );
  }
}

/// Resultado seguro de peek (sem e-mail completo).
@immutable
class InvitePeekInfo {
  final String invitationId;
  final String status;
  final String environmentName;
  final String environmentId;
  final DateTime? expiresAt;
  final String emailHint;

  const InvitePeekInfo({
    required this.invitationId,
    required this.status,
    required this.environmentName,
    required this.environmentId,
    this.expiresAt,
    required this.emailHint,
  });

  bool get isPending => status.toUpperCase() == 'PENDING';

  factory InvitePeekInfo.fromJson(Map<String, dynamic> json) {
    return InvitePeekInfo(
      invitationId: '${json['invitation_id'] ?? ''}',
      status: '${json['status'] ?? ''}',
      environmentName: '${json['environment_name'] ?? ''}',
      environmentId: '${json['congregation_id'] ?? ''}',
      expiresAt: DateTime.tryParse('${json['expires_at'] ?? ''}'),
      emailHint: '${json['email_hint'] ?? '***'}',
    );
  }
}

/// Instantâneo de sessão de identidade (conta + ambientes + seleção).
@immutable
class IdentitySession {
  final AuthAccount? account;
  final List<EnvironmentMembership> memberships;
  final EnvironmentMembership? selectedEnvironment;
  final bool restoring;
  final PendingInviteContext? pendingInvite;

  /// In-memory SDK session correlation only; never an authorization claim.
  final Object? authSessionStamp;

  const IdentitySession({
    this.account,
    this.memberships = const [],
    this.selectedEnvironment,
    this.restoring = false,
    this.pendingInvite,
    this.authSessionStamp,
  });

  static const empty = IdentitySession();

  bool get isAuthenticated => account != null;

  bool get hasEnvironment =>
      selectedEnvironment != null || memberships.any((m) => m.isActive);

  IdentitySession copyWith({
    AuthAccount? account,
    List<EnvironmentMembership>? memberships,
    EnvironmentMembership? selectedEnvironment,
    bool? restoring,
    PendingInviteContext? pendingInvite,
    bool clearAccount = false,
    bool clearSelectedEnvironment = false,
    bool clearPendingInvite = false,
  }) {
    return IdentitySession(
      account: clearAccount ? null : (account ?? this.account),
      authSessionStamp: clearAccount ? null : authSessionStamp,
      memberships: memberships ?? this.memberships,
      selectedEnvironment: clearSelectedEnvironment
          ? null
          : (selectedEnvironment ?? this.selectedEnvironment),
      restoring: restoring ?? this.restoring,
      pendingInvite: clearPendingInvite
          ? null
          : (pendingInvite ?? this.pendingInvite),
    );
  }
}
