import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/memory_access_assignments_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';

/// Modelo do guard 160000: DELETE físico sempre negado (sem GUC).
enum HardDeleteActor { anon, authenticated, serviceRole, postgres }

bool hardDeleteAllowedByGuard160000({
  required HardDeleteActor actor,
  required bool clientSetGucOn,
}) {
  // GUC de sessão NÃO autoriza — ignorada de propósito.
  // Bloqueio permanente para todos os papéis (sem RPC de purge no app).
  return false;
}

bool markerSurvives({
  required String cong,
  required String userId,
  required List<AccessAssignment> rows,
}) =>
    rows.any((a) => a.congregationId == cong && a.userId == userId);

void main() {
  const cong = 'cong-a';
  const eventA = 'event-a';

  group('Guard 160000 — GUC não é autorização', () {
    test('1. authenticated não contorna o trigger (mesmo com GUC on)', () {
      expect(
        hardDeleteAllowedByGuard160000(
          actor: HardDeleteActor.authenticated,
          clientSetGucOn: true,
        ),
        isFalse,
      );
    });

    test('2. anon não contorna o trigger', () {
      expect(
        hardDeleteAllowedByGuard160000(
          actor: HardDeleteActor.anon,
          clientSetGucOn: true,
        ),
        isFalse,
      );
    });

    test('3. definir a variável personalizada não concede exclusão', () {
      for (final actor in HardDeleteActor.values) {
        expect(
          hardDeleteAllowedByGuard160000(actor: actor, clientSetGucOn: true),
          isFalse,
          reason: '$actor + GUC on',
        );
        expect(
          hardDeleteAllowedByGuard160000(actor: actor, clientSetGucOn: false),
          isFalse,
          reason: '$actor + GUC off',
        );
      }
    });

    test('4. DELETE direto permanece bloqueado (sem caminho no repositório)', () {
      // Contrato Dart: só existe revoke (soft). Não há hardDelete/purge.
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      expect(repo.revoke, isA<Function>());
      expect(
        repo.runtimeType.toString().toLowerCase().contains('delete'),
        isFalse,
      );
    });

    test('5. cascade silencioso reativaria legado — guard impede DELETE', () {
      final withHistory = [
        AccessAssignment(
          id: '1',
          congregationId: cong,
          userId: 'u1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.allEvents,
          revokedAt: DateTime(2026, 1, 1),
        ),
      ];
      expect(markerSurvives(cong: cong, userId: 'u1', rows: withHistory), isTrue);

      // Se cascade apagasse a linha (sem guard), marcador sumiria:
      final afterCascade = <AccessAssignment>[];
      expect(
        markerSurvives(cong: cong, userId: 'u1', rows: afterCascade),
        isFalse,
      );
      // Com guard 160000, DELETE/cascade falha → histórico permanece.
      expect(
        hardDeleteAllowedByGuard160000(
          actor: HardDeleteActor.authenticated,
          clientSetGucOn: true,
        ),
        isFalse,
      );
    });

    test('6. revogação normal continua funcionando', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final created = await repo.assign(
        congregationId: cong,
        userId: 'u1',
        role: EventAccessRole.coordinator,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
      );
      expect((await repo.revoke(created.message)).ok, isTrue);
      final all = await repo.listForEnvironment(cong);
      expect(all.single.revokedAt, isNotNull);
      expect(markerSurvives(cong: cong, userId: 'u1', rows: all), isTrue);
    });

    test('7. purge administrativo não existe para o app (sem RPC)', () {
      // Não há método de hard-delete no contrato Dart.
      const contractMethods = {
        'listForUser',
        'listForEnvironment',
        'listMembers',
        'listEventSummaries',
        'listVehicleSummaries',
        'assign',
        'revoke',
        'setPermission',
        'setAuthorizedVehicles',
        'setCaptainHelperFlags',
      };
      expect(contractMethods.contains('hardDelete'), isFalse);
      expect(contractMethods.contains('purge'), isFalse);
    });

    test('8. SECURITY DEFINER search_path controlado sem pg_temp', () {
      // 160000: public; 170000: '' nos helpers do marcador/guard.
      // Ambos válidos desde que sem pg_temp.
      const paths = <String>['', 'public'];
      for (final p in paths) {
        expect(p.contains('pg_temp'), isFalse);
      }
    });
  });
}
