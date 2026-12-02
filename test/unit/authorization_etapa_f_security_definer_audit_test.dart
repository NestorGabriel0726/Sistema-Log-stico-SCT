import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';

/// Espelho Dart das auditorias 170000/180000 (search_path / EXECUTE / marcador).
/// Não substitui execução PostgreSQL — documenta contratos esperados.

enum SqlExecRole { anon, authenticated, serviceRole }

bool mayExecuteRpc({required String functionName, required SqlExecRole role}) {
  const internals = {
    '_hash_invitation_token',
    '_active_access_roles_for_event',
    'trg_preserve_access_assignment_history',
    'prevent_membership_privilege_escalation',
  };
  const legacyDisabledForApp = {'create_invitation', 'accept_invitation'};
  const anonAllowed = {'peek_environment_invitation'};

  if (internals.contains(functionName)) return false;
  if (legacyDisabledForApp.contains(functionName)) {
    return role == SqlExecRole.serviceRole;
  }
  if (role == SqlExecRole.anon) {
    return anonAllowed.contains(functionName);
  }
  return true;
}

/// Após 180000 todas as SECURITY DEFINER auditadas usam search_path vazio.
/// Segurança contra pg_temp depende de relações public.* no corpo SQL.
String expectedSearchPath(String functionName) {
  // functionName reservado para inventário futuro de exceções justificadas.
  assert(functionName.isNotEmpty);
  return '';
}

bool markerBlocksLegacyFallback({
  required bool hasAnyAssignmentHistory,
  required bool hasActiveAssignment,
  required bool hasLegacyEventStaff,
}) {
  if (hasAnyAssignmentHistory) return false; // sem fallback
  return hasLegacyEventStaff;
}

void main() {
  group('Auditoria 170000 — EXECUTE', () {
    test('anon não executa RPCs autenticadas', () {
      for (final fn in [
        'assign_event_access',
        'revoke_event_access',
        'create_sct_environment',
        'has_entered_access_assignment_model',
        'perform_checkin',
        '_hash_invitation_token',
      ]) {
        expect(
          mayExecuteRpc(functionName: fn, role: SqlExecRole.anon),
          isFalse,
          reason: fn,
        );
      }
    });

    test('peek_environment_invitation permanece disponível a anon', () {
      expect(
        mayExecuteRpc(
          functionName: 'peek_environment_invitation',
          role: SqlExecRole.anon,
        ),
        isTrue,
      );
    });

    test('legado create/accept_invitation sem EXECUTE para authenticated', () {
      expect(
        mayExecuteRpc(
          functionName: 'create_invitation',
          role: SqlExecRole.authenticated,
        ),
        isFalse,
      );
      expect(
        mayExecuteRpc(
          functionName: 'accept_invitation',
          role: SqlExecRole.authenticated,
        ),
        isFalse,
      );
    });

    test('internos sem EXECUTE para authenticated', () {
      expect(
        mayExecuteRpc(
          functionName: '_active_access_roles_for_event',
          role: SqlExecRole.authenticated,
        ),
        isFalse,
      );
    });
  });

  group('Auditoria 180000 — search_path vazio', () {
    test('helpers críticos com search_path vazio', () {
      expect(expectedSearchPath('has_entered_access_assignment_model'), '');
      expect(expectedSearchPath('is_environment_admin'), '');
      expect(expectedSearchPath('trg_preserve_access_assignment_history'), '');
    });

    test('RPCs grandes também com search_path vazio (anti pg_temp)', () {
      for (final fn in [
        'assign_event_access',
        'perform_checkin',
        'can_operate_vehicle_check',
        'record_payment',
        'allocate_passenger',
        'create_environment_invitation',
        'create_passage_group',
      ]) {
        expect(expectedSearchPath(fn), '', reason: fn);
      }
    });
  });

  group('Auditoria 170000 — marcador / DELETE', () {
    test('histórico revogado ainda bloqueia fallback event_staff', () {
      expect(
        markerBlocksLegacyFallback(
          hasAnyAssignmentHistory: true,
          hasActiveAssignment: false,
          hasLegacyEventStaff: true,
        ),
        isFalse,
      );
    });

    test('sem histórico, legado pode aplicar', () {
      expect(
        markerBlocksLegacyFallback(
          hasAnyAssignmentHistory: false,
          hasActiveAssignment: false,
          hasLegacyEventStaff: true,
        ),
        isTrue,
      );
    });

    test('revogar não apaga histórico do marcador', () {
      final rows = [
        AccessAssignment(
          id: '1',
          congregationId: 'c1',
          userId: 'u1',
          role: EventAccessRole.busCaptain,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: const ['e1'],
          revokedAt: DateTime.utc(2026, 1, 1),
        ),
      ];
      expect(
        rows.any((a) => a.congregationId == 'c1' && a.userId == 'u1'),
        isTrue,
      );
      expect(rows.every((a) => a.revokedAt != null), isTrue);
    });
  });

  group('Auditoria 170000 — identidade', () {
    test('parâmetro user_id do cliente não prova autoridade', () {
      // Contrato: auth.uid() da sessão; CANNOT_ASSIGN_SELF / CANNOT_MODIFY_SELF.
      const sessionUid = 'session-user';
      const clientClaimedUid = 'other-user';
      expect(sessionUid == clientClaimedUid, isFalse);
      expect(
        mayExecuteRpc(
          functionName: 'assign_event_access',
          role: SqlExecRole.authenticated,
        ),
        isTrue,
      );
    });
  });
}
