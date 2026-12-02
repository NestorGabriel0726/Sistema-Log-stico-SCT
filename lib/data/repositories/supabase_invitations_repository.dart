import 'package:supabase_flutter/supabase_flutter.dart';

import '../../domain/identity_models.dart';
import '../../domain/models.dart';
import '../../domain/repositories/invitations_repository.dart';
import 'supabase_error_mapper.dart';

class SupabaseInvitationsRepository implements InvitationsRepository {
  SupabaseInvitationsRepository(this._client);

  final SupabaseClient _client;

  @override
  Future<StoreResult> createEnvironmentInvitation({
    required String environmentId,
    required String email,
    int expiresInDays = 7,
    String? eventId,
  }) async {
    final mail = email.trim().toLowerCase();
    if (!mail.contains('@') || !mail.contains('.')) {
      return const StoreResult.error('Informe um e-mail válido.');
    }
    try {
      final raw = await _client.rpc(
        'create_environment_invitation',
        params: {
          'p_email': mail,
          'p_congregation_id': environmentId,
          'p_expires_in_days': expiresInDays.clamp(1, 30),
          'p_event_id': eventId,
        },
      );
      final map = Map<String, dynamic>.from(raw as Map);
      return StoreResult.ok(
        // Mensagem carrega JSON com token one-shot para a UI montar o link.
        _encodePayload(map),
      );
    } on AuthException catch (e) {
      return StoreResult.error(e.message);
    } catch (e) {
      return _mapInviteError(e);
    }
  }

  @override
  Future<List<EnvironmentInvitation>> listEnvironmentInvitations(
    String environmentId,
  ) async {
    try {
      final rows = await _client.rpc(
        'list_environment_invitations',
        params: {'p_congregation_id': environmentId},
      );
      final list = <EnvironmentInvitation>[];
      if (rows is List) {
        for (final row in rows) {
          if (row is Map) {
            list.add(
              EnvironmentInvitation.fromJson(Map<String, dynamic>.from(row)),
            );
          }
        }
      }
      return list;
    } catch (e) {
      throw StateError(_mapInviteError(e).message);
    }
  }

  @override
  Future<StoreResult> revokeEnvironmentInvitation(String invitationId) async {
    try {
      await _client.rpc(
        'revoke_environment_invitation',
        params: {'p_invitation_id': invitationId},
      );
      return const StoreResult.ok();
    } catch (e) {
      return _mapInviteError(e);
    }
  }

  @override
  Future<StoreResult> rotateEnvironmentInvitationToken(
    String invitationId,
  ) async {
    try {
      final raw = await _client.rpc(
        'rotate_environment_invitation_token',
        params: {'p_invitation_id': invitationId},
      );
      final map = Map<String, dynamic>.from(raw as Map);
      return StoreResult.ok(_encodePayload(map));
    } catch (e) {
      return _mapInviteError(e);
    }
  }

  @override
  Future<StoreResult> acceptEnvironmentInvitation({
    required String invitationId,
    required String token,
  }) async {
    try {
      final raw = await _client.rpc(
        'accept_environment_invitation',
        params: {'p_invitation_id': invitationId, 'p_token': token},
      );
      final map = Map<String, dynamic>.from(raw as Map);
      return StoreResult.ok('${map['congregation_id'] ?? ''}');
    } catch (e) {
      return _mapInviteError(e);
    }
  }

  @override
  Future<InvitePeekInfo?> peekEnvironmentInvitation({
    required String invitationId,
    required String token,
  }) async {
    try {
      final raw = await _client.rpc(
        'peek_environment_invitation',
        params: {'p_invitation_id': invitationId, 'p_token': token},
      );
      if (raw is! Map) return null;
      return InvitePeekInfo.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  String _encodePayload(Map<String, dynamic> map) {
    // Formato estável para a UI: invitation_id|token|expires_at|email
    final id = '${map['invitation_id'] ?? ''}';
    final token = '${map['token'] ?? ''}';
    final expires = '${map['expires_at'] ?? ''}';
    final email = '${map['email'] ?? ''}';
    return '$id|$token|$expires|$email';
  }

  StoreResult _mapInviteError(Object error) {
    final text = error.toString();
    const codes = <String, String>{
      'PERMISSION_DENIED': 'Sem permissão para esta operação de convite.',
      'INVALID_EMAIL': 'Informe um e-mail válido.',
      'CONGREGATION_NOT_FOUND': 'Ambiente não encontrado.',
      'EVENT_NOT_FOUND': 'Evento inválido para este ambiente.',
      'INVITATION_NOT_FOUND': 'Convite inválido.',
      'INVALID_INVITATION_TOKEN': 'Convite inválido.',
      'INVITATION_EXPIRED': 'Este convite expirou.',
      'INVITATION_REVOKED': 'Este convite foi revogado.',
      'INVITATION_ALREADY_ACCEPTED': 'Este convite já foi utilizado.',
      'INVITATION_NOT_PENDING': 'Este convite não está mais pendente.',
      'EMAIL_MISMATCH':
          'Esta conta não corresponde ao convite. Entre com o e-mail convidado.',
      'INVITATION_KIND_UNSUPPORTED': 'Tipo de convite não suportado.',
    };
    for (final entry in codes.entries) {
      if (text.contains(entry.key)) {
        return StoreResult.error(entry.value);
      }
    }
    return mapSupabaseError(error);
  }
}

/// Interpreta o payload one-shot retornado por create/rotate.
({String invitationId, String token, String expiresAt, String email})?
parseInvitationCreatePayload(String message) {
  final parts = message.split('|');
  if (parts.length < 2) return null;
  return (
    invitationId: parts[0],
    token: parts[1],
    expiresAt: parts.length > 2 ? parts[2] : '',
    email: parts.length > 3 ? parts[3] : '',
  );
}
