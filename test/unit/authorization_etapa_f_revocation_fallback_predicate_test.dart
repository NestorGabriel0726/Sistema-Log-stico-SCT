import 'package:flutter_test/flutter_test.dart';

/// Espelha a condição SQL `has_entered_access_assignment_model`:
/// EXISTS access_assignments WHERE congregation_id + user_id (qualquer revoked_at).
bool hasEnteredAccessAssignmentModel({
  required String congregationId,
  required String userId,
  required List<({String congregationId, String userId, DateTime? revokedAt})>
  rows,
}) {
  return rows.any(
    (a) => a.congregationId == congregationId && a.userId == userId,
  );
}

bool legacyFallbackAllowed({
  required String congregationId,
  required String userId,
  required List<({String congregationId, String userId, DateTime? revokedAt})>
  rows,
}) => !hasEnteredAccessAssignmentModel(
  congregationId: congregationId,
  userId: userId,
  rows: rows,
);

void main() {
  const congA = 'cong-a';
  const congB = 'cong-b';
  const legacy = 'user-legacy';
  const active = 'user-active';
  const revoked = 'user-revoked';
  const otherEnv = 'user-other-env';

  final rows = <({String congregationId, String userId, DateTime? revokedAt})>[
    (congregationId: congA, userId: active, revokedAt: null),
    (congregationId: congA, userId: revoked, revokedAt: DateTime(2026, 1, 1)),
    (congregationId: congB, userId: otherEnv, revokedAt: null),
  ];

  group('Marcador SQL espelhado — fallback após revogação', () {
    test('1. conta somente legada continua com fallback transitório', () {
      expect(
        hasEnteredAccessAssignmentModel(
          congregationId: congA,
          userId: legacy,
          rows: rows,
        ),
        isFalse,
      );
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: legacy,
          rows: rows,
        ),
        isTrue,
      );
    });

    test('2. atribuição nova ativa ignora privilégios legados', () {
      expect(
        hasEnteredAccessAssignmentModel(
          congregationId: congA,
          userId: active,
          rows: rows,
        ),
        isTrue,
      );
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: active,
          rows: rows,
        ),
        isFalse,
      );
    });

    test('3. atribuição nova revogada NÃO recupera legado', () {
      expect(
        hasEnteredAccessAssignmentModel(
          congregationId: congA,
          userId: revoked,
          rows: rows,
        ),
        isTrue,
      );
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: revoked,
          rows: rows,
        ),
        isFalse,
      );
    });

    test('4. atribuição expirada (revoked_at) não recupera privilégios', () {
      // Schema sem expires_at; revoked_at é o soft-end.
      final expired = rows
          .where((r) => r.userId == revoked && r.revokedAt != null)
          .toList();
      expect(expired, isNotEmpty);
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: revoked,
          rows: rows,
        ),
        isFalse,
      );
    });

    test('5. revogar não reativa: active→revoked mantém entered', () {
      final before = <({String congregationId, String userId, DateTime? revokedAt})>[
        (congregationId: congA, userId: active, revokedAt: null),
      ];
      final after = <({String congregationId, String userId, DateTime? revokedAt})>[
        (
          congregationId: congA,
          userId: active,
          revokedAt: DateTime(2026, 11, 30),
        ),
      ];
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: active,
          rows: before,
        ),
        isFalse,
      );
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: active,
          rows: after,
        ),
        isFalse,
        reason: 'revogação não reabre event_staff',
      );
    });

    test('6. regra por ambiente, independente do evento', () {
      expect(
        hasEnteredAccessAssignmentModel(
          congregationId: congA,
          userId: revoked,
          rows: rows,
        ),
        isTrue,
      );
      // Qualquer evento de congA usa o mesmo marcador.
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: revoked,
          rows: rows,
        ),
        isFalse,
      );
    });

    test('7. atribuições em outro ambiente não alteram precedência local', () {
      expect(
        hasEnteredAccessAssignmentModel(
          congregationId: congA,
          userId: otherEnv,
          rows: rows,
        ),
        isFalse,
      );
      expect(
        legacyFallbackAllowed(
          congregationId: congA,
          userId: otherEnv,
          rows: rows,
        ),
        isTrue,
      );
      expect(
        hasEnteredAccessAssignmentModel(
          congregationId: congB,
          userId: otherEnv,
          rows: rows,
        ),
        isTrue,
      );
    });
  });
}
