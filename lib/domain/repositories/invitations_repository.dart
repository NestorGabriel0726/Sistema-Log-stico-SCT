import '../identity_models.dart';
import '../models.dart';

/// Contratos de convite de ambiente (Etapa B). Independente do backend operacional.
abstract class InvitationsRepository {
  Future<StoreResult> createEnvironmentInvitation({
    required String environmentId,
    required String email,
    int expiresInDays = 7,
    String? eventId,
  });

  Future<List<EnvironmentInvitation>> listEnvironmentInvitations(
    String environmentId,
  );

  Future<StoreResult> revokeEnvironmentInvitation(String invitationId);

  Future<StoreResult> rotateEnvironmentInvitationToken(String invitationId);

  Future<StoreResult> acceptEnvironmentInvitation({
    required String invitationId,
    required String token,
  });

  Future<InvitePeekInfo?> peekEnvironmentInvitation({
    required String invitationId,
    required String token,
  });
}
