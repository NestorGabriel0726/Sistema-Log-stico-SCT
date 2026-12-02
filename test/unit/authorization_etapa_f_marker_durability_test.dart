import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/memory_access_assignments_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';

/// Espelho do marcador SQL (EXISTS por user+congregation, qualquer revoked_at).
bool entered({
  required String cong,
  required String userId,
  required Iterable<AccessAssignment> all,
}) => all.any((a) => a.congregationId == cong && a.userId == userId);

bool legacyOk({
  required String cong,
  required String userId,
  required Iterable<AccessAssignment> all,
}) => !entered(cong: cong, userId: userId, all: all);

void main() {
  const congA = 'cong-a';
  const congB = 'cong-b';
  const eventA = 'event-a';
  const bus1 = 'bus-1';

  group('Durabilidade do marcador de ingresso', () {
    test('1. revogar a última atribuição não apaga o marcador', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final created = await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.coordinator,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
      );
      expect(created.ok, isTrue);
      final id = created.message;
      var all = await repo.listForEnvironment(congA);
      expect(entered(cong: congA, userId: 'u1', all: all), isTrue);

      expect((await repo.revoke(id)).ok, isTrue);
      all = await repo.listForEnvironment(congA);
      // Memória mantém o registro com revokedAt (espelha soft-revoke SQL).
      expect(all.single.revokedAt, isNotNull);
      expect(entered(cong: congA, userId: 'u1', all: all), isTrue);
      expect(legacyOk(cong: congA, userId: 'u1', all: all), isFalse);
    });

    test('2. revogar todas as atribuições não reativa o legado', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final a = await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
        vehicleIds: const [bus1],
      );
      final b = await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.captainHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
        vehicleIds: const [bus1],
      );
      await repo.revoke(a.message);
      await repo.revoke(b.message);
      final all = await repo.listForEnvironment(congA);
      expect(all.every((x) => x.revokedAt != null), isTrue);
      expect(legacyOk(cong: congA, userId: 'u1', all: all), isFalse);
    });

    test('3. revogar veículos não altera ingresso no modelo novo', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final created = await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
        vehicleIds: const [bus1],
      );
      await repo.setAuthorizedVehicles(
        assignmentId: created.message,
        vehicleIds: const [],
        vehicleEventIds: const {bus1: eventA},
      );
      final all = await repo.listForEnvironment(congA);
      expect(all.single.authorizedVehicleIds, isEmpty);
      expect(all.single.revokedAt, isNull);
      expect(entered(cong: congA, userId: 'u1', all: all), isTrue);
      expect(legacyOk(cong: congA, userId: 'u1', all: all), isFalse);
    });

    test('4. revogar permissões não altera a precedência entre modelos', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final created = await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.coordinatorHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
        permissions: {SctPermission.exportLists: true},
      );
      await repo.setPermission(
        assignmentId: created.message,
        permission: SctPermission.exportLists,
        granted: false,
      );
      final all = await repo.listForEnvironment(congA);
      expect(all.single.permissions[SctPermission.exportLists], isFalse);
      expect(legacyOk(cong: congA, userId: 'u1', all: all), isFalse);
    });

    test('5. alterar perfil (nova atribuição) não apaga o histórico', () async {
      final repo = MemoryAccessAssignmentsRepository(
        actorUserId: 'admin',
        actorIsAdmin: true,
      );
      final first = await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.busCaptain,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
        vehicleIds: const [bus1],
      );
      await repo.revoke(first.message);
      await repo.assign(
        congregationId: congA,
        userId: 'u1',
        role: EventAccessRole.coordinatorHelper,
        scopeKind: AssignmentScopeKind.specificEvent,
        eventIds: const [eventA],
      );
      final all = await repo.listForEnvironment(congA);
      expect(all.length, 2);
      expect(all.where((a) => a.revokedAt != null), isNotEmpty);
      expect(entered(cong: congA, userId: 'u1', all: all), isTrue);
    });

    test('6. exclusão física do último registro reativaria legado (risco documentado)', () {
      final before = [
        AccessAssignment(
          id: '1',
          congregationId: congA,
          userId: 'u1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.allEvents,
          revokedAt: DateTime(2026, 1, 1),
        ),
      ];
      expect(legacyOk(cong: congA, userId: 'u1', all: before), isFalse);

      // Simula DELETE físico proibido pelo trigger SQL (150000).
      final after = <AccessAssignment>[];
      expect(
        legacyOk(cong: congA, userId: 'u1', all: after),
        isTrue,
        reason: 'sem trigger, DELETE físico reativaria legado — migr. 150000 bloqueia',
      );
    });

    test('7. regra isolada por ambiente', () {
      final rows = [
        AccessAssignment(
          id: '1',
          congregationId: congB,
          userId: 'u1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.allEvents,
        ),
      ];
      expect(entered(cong: congA, userId: 'u1', all: rows), isFalse);
      expect(legacyOk(cong: congA, userId: 'u1', all: rows), isTrue);
      expect(entered(cong: congB, userId: 'u1', all: rows), isTrue);
      expect(legacyOk(cong: congB, userId: 'u1', all: rows), isFalse);
    });

    test('8. sem registro novo → somente regra transitória legada', () {
      expect(
        legacyOk(cong: congA, userId: 'never-migrated', all: const []),
        isTrue,
      );
      expect(
        entered(cong: congA, userId: 'never-migrated', all: const []),
        isFalse,
      );
    });
  });

  group('Consistência conceitual das funções SQL', () {
    test('marcador ignora revoked_at; active exige revoked_at null', () {
      final rows = [
        AccessAssignment(
          id: '1',
          congregationId: congA,
          userId: 'u1',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.allEvents,
          revokedAt: DateTime(2026, 1, 1),
        ),
      ];
      expect(entered(cong: congA, userId: 'u1', all: rows), isTrue);
      expect(rows.any((a) => a.isActive), isFalse);
      expect(legacyOk(cong: congA, userId: 'u1', all: rows), isFalse);
    });

    test('NULL/vazio: sem user ou cong → não ingressou', () {
      expect(entered(cong: '', userId: 'u1', all: const []), isFalse);
      expect(entered(cong: congA, userId: '', all: const []), isFalse);
    });
  });
}
