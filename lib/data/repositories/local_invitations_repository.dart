import '../../domain/identity_models.dart';
import '../../domain/models.dart';
import '../../domain/repositories/invitations_repository.dart';

/// Stub do modo local/demo — convites exigem autenticação remota.
class LocalInvitationsRepository implements InvitationsRepository {
  const LocalInvitationsRepository();

  static const _remoteOnly = StoreResult.error(
    'Convites de ambiente estão disponíveis apenas com autenticação Supabase '
    '(SCT_AUTH_MODE=supabase).',
  );

  @override
  Future<StoreResult> createEnvironmentInvitation({
    required String environmentId,
    required String email,
    int expiresInDays = 7,
    String? eventId,
  }) async => _remoteOnly;

  @override
  Future<List<EnvironmentInvitation>> listEnvironmentInvitations(
    String environmentId,
  ) async => const [];

  @override
  Future<StoreResult> revokeEnvironmentInvitation(String invitationId) async =>
      _remoteOnly;

  @override
  Future<StoreResult> rotateEnvironmentInvitationToken(
    String invitationId,
  ) async => _remoteOnly;

  @override
  Future<StoreResult> acceptEnvironmentInvitation({
    required String invitationId,
    required String token,
  }) async => _remoteOnly;

  @override
  Future<InvitePeekInfo?> peekEnvironmentInvitation({
    required String invitationId,
    required String token,
  }) async => null;
}
