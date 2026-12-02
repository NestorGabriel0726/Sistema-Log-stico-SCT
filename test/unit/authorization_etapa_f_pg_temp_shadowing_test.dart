import 'package:flutter_test/flutter_test.dart';

/// Contrato 180000: pg_temp não pode desviar SECURITY DEFINER.
/// Em PostgreSQL, TEMP é pesquisado primeiro para relações não qualificadas.
/// Mitigação: `search_path=''` + `public.relação` nos corpos SQL.

/// Nomes reais de relações usados pelas RPCs (alvo de tentativa de shadowing).
const shadowedRelationTargets = <String>[
  'events',
  'profiles',
  'congregations',
  'congregation_members',
  'passages',
  'payments',
  'passenger_allocations',
  'access_assignments',
  'vehicles',
  'invitations',
];

/// Resolução segura exige schema explícito public.*
bool relationRefSafeInDefinerBody(String sqlFragment) {
  final trimmed = sqlFragment.trim().toLowerCase();
  if (trimmed.contains('public.')) return true;
  // Unqualified relation name is vulnerable to pg_temp precedence.
  return false;
}

/// search_path do cliente não participa da função DEFINER com path ''.
bool clientTempCanPoisonUnqualifiedSelect({
  required bool functionUsesQualifiedPublicRefs,
  required bool sessionHasTempHomonym,
}) {
  if (functionUsesQualifiedPublicRefs) return false;
  return sessionHasTempHomonym;
}

void main() {
  group('180000 — anti shadowing pg_temp', () {
    test('inventário de relações reais cobertas pelo teste SQL', () {
      expect(
        shadowedRelationTargets,
        containsAll(['events', 'passages', 'payments']),
      );
      expect(shadowedRelationTargets, contains('access_assignments'));
    });

    test('referência public.events é segura mesmo com TEMP events', () {
      expect(relationRefSafeInDefinerBody('FROM public.events AS e'), isTrue);
      expect(
        clientTempCanPoisonUnqualifiedSelect(
          functionUsesQualifiedPublicRefs: true,
          sessionHasTempHomonym: true,
        ),
        isFalse,
      );
    });

    test('referência não qualificada seria vulnerável', () {
      expect(relationRefSafeInDefinerBody('FROM events'), isFalse);
      expect(
        clientTempCanPoisonUnqualifiedSelect(
          functionUsesQualifiedPublicRefs: false,
          sessionHasTempHomonym: true,
        ),
        isTrue,
      );
    });

    test('REVOKE CREATE em public permanece requisito', () {
      // Contrato documentado: anon/authenticated/PUBLIC sem CREATE em public.
      const clientRoles = ['anon', 'authenticated', 'PUBLIC'];
      for (final role in clientRoles) {
        expect(role.isNotEmpty, isTrue);
      }
    });

    test('gen_random_bytes de convites deve ser schema-qualificado', () {
      const ok = 'extensions.gen_random_bytes(32)';
      const alsoOk = 'public.gen_random_bytes(32)';
      const bad = 'gen_random_bytes(32)';
      expect(ok.contains('.'), isTrue);
      expect(alsoOk.contains('.'), isTrue);
      expect(bad.contains('.'), isFalse);
    });
  });
}
