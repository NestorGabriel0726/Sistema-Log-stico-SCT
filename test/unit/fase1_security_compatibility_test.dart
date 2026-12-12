import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_mappers.dart';
import 'package:transport_logistics/data/repositories/supabase_receipts_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  group('Fase 1 — Contrato estrutural das migrations SQL', () {
    late String stopsMigration;
    late String enumMigration;
    late String securityMigration;

    setUpAll(() {
      String readNormalized(String path) =>
          File(path).readAsStringSync().replaceAll('\r\n', '\n');

      stopsMigration = readNormalized(
        'supabase/migrations/20261110000000_stops_and_captain_restrictions.sql',
      );
      enumMigration = readNormalized(
        'supabase/migrations/20261201120000_fase1_enum_colo_and_checkin_outcome.sql',
      );
      securityMigration = readNormalized(
        'supabase/migrations/20261201120100_fase1_security_rls_views_rpcs.sql',
      );
    });

    test(
      'assign_vehicle_staff corrigido para 6 UUIDs em 20261110000000 (sem 4 UUIDs)',
      () {
        expect(
          stopsMigration,
          isNot(
            contains('public.assign_vehicle_staff(UUID, UUID, UUID, UUID)'),
          ),
        );
        expect(
          stopsMigration,
          contains(
            'REVOKE ALL ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID) FROM PUBLIC, anon;',
          ),
        );
        expect(
          stopsMigration,
          contains(
            'GRANT EXECUTE ON FUNCTION public.assign_vehicle_staff(UUID, UUID, UUID, UUID, UUID, UUID) TO authenticated, service_role;',
          ),
        );
      },
    );

    test('sobrecargas antigas de 2 parâmetros são removidas explicitamente', () {
      expect(
        securityMigration,
        contains(
          'DROP FUNCTION IF EXISTS public.allocate_passenger(UUID, UUID);',
        ),
      );
      expect(
        securityMigration,
        contains(
          'DROP FUNCTION IF EXISTS public.relocate_passenger(UUID, UUID);',
        ),
      );
      expect(
        securityMigration,
        contains(
          'DROP FUNCTION IF EXISTS public.perform_checkin(UUID, public.trip_direction);',
        ),
      );
    });

    test(
      'enum COLO e check_in_outcome isolados em migration prévia (evita 55P04)',
      () {
        expect(
          enumMigration,
          contains(
            "ALTER TYPE public.passenger_category ADD VALUE IF NOT EXISTS 'COLO';",
          ),
        );
        expect(
          enumMigration,
          contains(
            "CREATE TYPE public.check_in_outcome AS ENUM ('ATTENDED', 'ABSENT')",
          ),
        );
        expect(
          enumMigration,
          contains(
            "ADD COLUMN IF NOT EXISTS outcome public.check_in_outcome NOT NULL DEFAULT 'ATTENDED'",
          ),
        );
      },
    );

    test('as 3 views usam security_invoker = true e bloqueiam PUBLIC/anon', () {
      for (final view in [
        'passage_financial_summary',
        'vehicle_daily_capacity_summary',
        'passenger_operational_list',
      ]) {
        expect(
          securityMigration,
          contains(
            'CREATE VIEW public.$view\nWITH (security_invoker = true) AS',
          ),
          reason: view,
        );
        expect(
          securityMigration,
          contains('REVOKE ALL ON public.$view FROM PUBLIC, anon;'),
          reason: view,
        );
      }
    });

    test('profiles, audit_logs, events, people e storage endurecidos sem brechas', () {
      // profiles: sem leitura global de outros usuários
      expect(
        securityMigration,
        contains(
          'DROP POLICY IF EXISTS "Profiles are viewable by authenticated users" ON public.profiles;',
        ),
      );
      expect(securityMigration, contains('USING (id = auth.uid());'));

      // audit_logs: sem event_id IS NULL aberto e sem e-mail em after_data
      expect(
        securityMigration,
        isNot(RegExp(r'\b(?<!_|p_|v_)event_id IS NULL OR\b')),
      );
      expect(
        securityMigration,
        contains(
          'event_id IS NULL\n            AND congregation_id IS NOT NULL\n            AND public.is_environment_admin(congregation_id)',
        ),
      );
      final inviteAuditStart = securityMigration.indexOf(
        "'CREATE_ENVIRONMENT_INVITATION'",
      );
      final inviteAuditEnd = securityMigration.indexOf(
        'RETURN pg_catalog.jsonb_build_object',
        inviteAuditStart,
      );
      expect(inviteAuditStart, greaterThan(0));
      expect(inviteAuditEnd, greaterThan(inviteAuditStart));
      expect(
        securityMigration.substring(inviteAuditStart, inviteAuditEnd),
        isNot(contains('v_clean_email')),
      );

      // events, people, event_passengers e payments: separação explícita TO authenticated
      expect(
        securityMigration,
        contains('CREATE POLICY "events_insert_admin_only"'),
      );
      expect(
        securityMigration,
        contains('CREATE OR REPLACE FUNCTION public.can_view_person('),
      );
      expect(
        securityMigration,
        contains('USING (public.can_view_person(id, congregation_id));'),
      );
      expect(
        securityMigration,
        contains('CREATE POLICY "people_insert_authorized"'),
      );
      expect(
        securityMigration,
        contains('CREATE POLICY "people_delete_admin_only"'),
      );
      expect(
        securityMigration,
        contains('CREATE POLICY "payments_insert_financial_only"'),
      );
      expect(
        securityMigration,
        contains('CREATE POLICY "event_passengers_insert_authorized"'),
      );
      // event_days usa sequence_order (não day_sequence)
      expect(securityMigration, isNot(contains('day_sequence')));
      expect(securityMigration, contains('sequence_order'));

      // check-in: sem no-op (NULL;) para ajudante desabilitado
      expect(
        securityMigration,
        isNot(contains('THEN\n        NULL;\n    END IF;')),
      );
      expect(
        securityMigration,
        contains("RAISE EXCEPTION 'CHECKIN_DISABLED_FOR_HELPER';"),
      );

      // allowlist fechada de permissões e proteção ALL_EVENTS
      expect(
        securityMigration,
        contains("RAISE EXCEPTION 'INVALID_PERMISSION_KEY';"),
      );
      expect(
        securityMigration,
        contains('_coordinator_covers_full_assignment'),
      );

      // storage sem cast direto split_part(...)::UUID
      expect(securityMigration, contains('public.try_parse_uuid'));
      expect(
        securityMigration,
        contains('public.can_access_receipt_storage_path'),
      );
      expect(
        securityMigration,
        contains('CREATE POLICY "Financial staff can insert receipt metadata"'),
      );

      // rls_auto_enable revogado sem desativar event trigger
      expect(
        securityMigration,
        contains(
          "REVOKE ALL ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated",
        ),
      );

      // update_allocation_stop RPC atômica presente
      expect(
        securityMigration,
        contains('CREATE OR REPLACE FUNCTION public.update_allocation_stop('),
      );

      // Nenhuma função na nova migration usa pg_temp em search_path
      expect(
        securityMigration,
        isNot(contains('search_path = public, pg_temp')),
      );
    });
  });

  group('Fase 1 — Compatibilidade de Mappers SQL ↔ Flutter', () {
    test(
      'COLO serializa corretamente e EXEMPT é rejeitado explicitamente sem virar COLO',
      () {
        expect(pgPassengerCategory(PassengerCategory.colo), 'COLO');
        expect(passengerCategoryFromPg('COLO'), PassengerCategory.colo);
        expect(isLegacyExemptCategory('EXEMPT'), isTrue);
        expect(isLegacyExemptCategory('COLO'), isFalse);
        expect(
          () => passengerCategoryFromPg('EXEMPT'),
          throwsA(isA<RemoteSchemaIncompatibleException>()),
        );
      },
    );

    test('Regras de negócio de COLO e MENOR preservadas intactas', () {
      final eventDate = DateTime(2026, 11, 20);
      // Colo < 6 anos → isento e não ocupa assento
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.colo,
          birthDate: DateTime(2021, 12, 1),
          eventDate: eventDate,
          minimumPayingAge: 6,
        ),
        isFalse,
      );
      expect(PassengerDomain.occupiesSeatInContext(PassengerCategory.colo, birthDate: DateTime(2021, 12, 1), eventDate: eventDate, minimumPayingAge: 6), isFalse);

      // Colo >= 6 anos → paga e ocupa assento
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.colo,
          birthDate: DateTime(2020, 11, 20),
          eventDate: eventDate,
          minimumPayingAge: 6,
        ),
        isTrue,
      );

      expect(PassengerDomain.occupiesSeatInContext(PassengerCategory.colo, birthDate: DateTime(2020, 11, 20), eventDate: eventDate, minimumPayingAge: 6), isTrue);

      // Menor < 6 anos → paga e ocupa assento
      expect(
        PassengerDomain.isPayingPassenger(
          PassengerCategory.minor,
          birthDate: DateTime(2022, 1, 1),
          eventDate: eventDate,
          minimumPayingAge: 6,
        ),
        isTrue,
      );
      expect(PassengerDomain.occupiesSeatInContext(PassengerCategory.minor, birthDate: null, eventDate: null, minimumPayingAge: null), isTrue);
    });

    test('vehicleFromRow lê colunas reais operational_* do SQL (Etapa C)', () {
      final vehicle = vehicleFromRow({
        'id': 'veh-1',
        'event_id': 'evt-1',
        'name': 'Ônibus 01',
        'type': 'BUS',
        'physical_capacity': 48,
        'local_capacity': 46,
        'operational_captain_person_id': 'person-cap-1',
        'operational_captain_name': 'João Capitão',
        'operational_helper_person_id': 'person-help-1',
        'operational_helper_name': 'Pedro Ajudante',
      });

      expect(vehicle.captainPersonId, 'person-cap-1');
      expect(vehicle.captainPassengerId, isNull);
      expect(vehicle.captainName, 'João Capitão');
      expect(vehicle.helperPersonId, 'person-help-1');
      expect(vehicle.helperPassengerId, isNull);
      expect(vehicle.helperName, 'Pedro Ajudante');
    });

    test(
      'passengerFromRow e passengerDraftToRpc utilizam responsible_passenger_id sem confundir com responsible_person_id',
      () {
        final passenger = passengerFromRow({
          'id': 'ep-1',
          'event_id': 'evt-1',
          'full_name_snapshot': 'Bebê Colo',
          'document_type_snapshot': 'Certidão',
          'document_number_snapshot': '12345',
          'birth_date_snapshot': '2024-03-10',
          'category': 'COLO',
          'responsible_person_id': 'person-resp-1',
          'responsible_passenger_id': 'ep-resp-1',
          'responsible_name_snapshot': 'Maria Mãe',
          'passenger_days': [
            {'event_day_id': 'day-1'},
          ],
          'passage_passengers': [
            {'passage_id': 'pas-1'},
          ],
        });

        expect(passenger.category, PassengerCategory.colo);
        expect(passenger.responsiblePassengerId, 'ep-resp-1');
        expect(passenger.responsibleName, 'Maria Mãe');

        // Se só vier responsible_person_id (people.id) sem responsible_passenger_id,
        // não deve expor people.id como Passenger.responsiblePassengerId.
        final legacyWithoutPassengerId = passengerFromRow({
          'id': 'ep-2',
          'event_id': 'evt-1',
          'full_name_snapshot': 'Bebê Legado',
          'category': 'COLO',
          'responsible_person_id': 'person-resp-1',
          'responsible_name_snapshot': 'Maria Mãe',
          'passenger_days': const [],
          'passage_passengers': const [],
        });
        expect(legacyWithoutPassengerId.responsiblePassengerId, isNull);
        expect(legacyWithoutPassengerId.responsibleName, 'Maria Mãe');

        final rpcPayload = passengerDraftToRpc(
          PassengerDraft(
            id: 'draft_2',
            name: 'Bebê Colo',
            documentType: 'Certidão',
            documentNumber: '12345',
            birthDate: DateTime(2024, 3, 10),
            category: PassengerCategory.colo,
            responsibleName: 'Maria Mãe',
            responsiblePassengerId: 'draft_1',
            dayIds: const ['day-1'],
          ),
        );
        expect(rpcPayload['category'], 'COLO');
        expect(rpcPayload['id'], 'draft_2');
        expect(rpcPayload['responsible_passenger_id'], 'draft_1');
        expect(rpcPayload.containsKey('responsible_person_id'), isFalse);
      },
    );

    test('CheckInOutcome.absent e attended preservados em ida e volta', () {
      expect(pgCheckInOutcome(CheckInOutcome.attended), 'ATTENDED');
      expect(pgCheckInOutcome(CheckInOutcome.absent), 'ABSENT');
      expect(checkInOutcomeFromPg('ATTENDED'), CheckInOutcome.attended);
      expect(checkInOutcomeFromPg('ABSENT'), CheckInOutcome.absent);
      expect(checkInOutcomeFromPg(null), CheckInOutcome.attended);

      final outboundAbsent = checkInFromRow({
        'passenger_allocation_id': 'alloc-1',
        'trip_direction': 'OUTBOUND',
        'checked_in_at': '2026-11-20T06:00:00Z',
        'outcome': 'ABSENT',
      });
      final returnAttended = checkInFromRow({
        'passenger_allocation_id': 'alloc-1',
        'trip_direction': 'RETURN',
        'checked_in_at': '2026-11-20T18:00:00Z',
        'outcome': 'ATTENDED',
      });

      expect(outboundAbsent.direction, 'OUTBOUND');
      expect(outboundAbsent.outcome, CheckInOutcome.absent);
      expect(outboundAbsent.isAbsent, isTrue);

      expect(returnAttended.direction, 'RETURN');
      expect(returnAttended.outcome, CheckInOutcome.attended);
      expect(returnAttended.isAttended, isTrue);
    });
  });

  group('Fase 1 — Storage e Validação de Upload de Comprovantes', () {
    const validEventId = '11111111-1111-4111-8111-111111111111';
    const validPaymentId = '22222222-2222-4222-8222-222222222222';

    test('aceita comprovante válido (JPEG/PNG/WEBP/PDF até 10 MB)', () {
      for (final mime in [
        'image/jpeg',
        'image/png',
        'image/webp',
        'application/pdf',
      ]) {
        expect(
          SupabaseReceiptsRepository.validateUploadInput(
            eventId: validEventId,
            paymentId: validPaymentId,
            fileName: 'comprovante.pdf',
            byteLength: 1024,
            mimeType: mime,
          ),
          isNull,
          reason: mime,
        );
      }
    });

    test(
      'recusa MIME type inválido, tamanho excessivo e path traversal / UUID inválido',
      () {
        expect(
          SupabaseReceiptsRepository.validateUploadInput(
            eventId: validEventId,
            paymentId: validPaymentId,
            fileName: 'script.exe',
            byteLength: 500,
            mimeType: 'application/octet-stream',
          ),
          isNotNull,
        );
        expect(
          SupabaseReceiptsRepository.validateUploadInput(
            eventId: validEventId,
            paymentId: validPaymentId,
            fileName: 'grande.jpg',
            byteLength: SupabaseReceiptsRepository.maxFileSizeBytes + 1,
            mimeType: 'image/jpeg',
          ),
          isNotNull,
        );
        expect(
          SupabaseReceiptsRepository.validateUploadInput(
            eventId: 'nao-e-uuid',
            paymentId: validPaymentId,
            fileName: 'recibo.jpg',
            byteLength: 500,
            mimeType: 'image/jpeg',
          ),
          isNotNull,
        );
        expect(
          SupabaseReceiptsRepository.validateUploadInput(
            eventId: validEventId,
            paymentId: validPaymentId,
            fileName: '../outro-evento/recibo.jpg',
            byteLength: 500,
            mimeType: 'image/jpeg',
          ),
          isNotNull,
        );
      },
    );
  });

  group(
    'Fase 1 — Leitura financeira obrigatória, permissões e mapeamento de erros',
    () {
      test(
        'Ajudante do Coordenador sempre lê financeiro/comprovantes; Capitão bloqueado',
        () {
          const resolver = PermissionResolver();
          const cong = 'cong-1';
          const ev = 'evt-1';

          final helperCtx = AuthorizationContext(
            userId: 'u-helper',
            congregationId: cong,
            isCongregationMember: true,
            membershipActive: true,
            assignments: const [
              AccessAssignment(
                id: 'a-helper',
                congregationId: cong,
                userId: 'u-helper',
                role: EventAccessRole.coordinatorHelper,
                scopeKind: AssignmentScopeKind.specificEvent,
                eventIds: [ev],
                permissions: {}, // zero permissões operacionais marcadas
              ),
            ],
            eventCongregationIds: const {ev: cong},
          );

          final captainCtx = AuthorizationContext(
            userId: 'u-cap',
            congregationId: cong,
            isCongregationMember: true,
            membershipActive: true,
            assignments: const [
              AccessAssignment(
                id: 'a-cap',
                congregationId: cong,
                userId: 'u-cap',
                role: EventAccessRole.busCaptain,
                scopeKind: AssignmentScopeKind.specificEvent,
                eventIds: [ev],
                authorizedVehicleIds: ['veh-1'],
              ),
            ],
            eventCongregationIds: const {ev: cong},
            vehicleEventIds: const {'veh-1': ev},
          );

          expect(
            resolver.can(
              helperCtx,
              SctPermission.viewFinancialData,
              eventId: ev,
            ),
            isTrue,
          );
          expect(
            resolver.can(helperCtx, SctPermission.viewReceipts, eventId: ev),
            isTrue,
          );
          expect(
            resolver.can(
              captainCtx,
              SctPermission.viewFinancialData,
              eventId: ev,
            ),
            isFalse,
          );
          expect(
            resolver.can(captainCtx, SctPermission.viewReceipts, eventId: ev),
            isFalse,
          );
        },
      );

      test('mapSupabaseError traduz novos códigos de erro da Fase 1', () {
        expect(
          mapSupabaseError(Exception('INVALID_PERMISSION_KEY')).message,
          contains('permissão'),
        );
        expect(
          mapSupabaseError(
            Exception('VIEW_FINANCIAL_NOT_CONFIGURABLE'),
          ).message,
          contains('leitura financeira'),
        );
        expect(
          mapSupabaseError(Exception('DEPRECATED_CATEGORY_EXEMPT')).message,
          contains('EXEMPT'),
        );
        expect(
          mapSupabaseError(Exception('CHECKIN_DISABLED_FOR_HELPER')).message,
          contains('ajudante'),
        );
      });
    },
  );
}
