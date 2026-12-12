import 'dart:convert';
import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/auth_mode.dart';
import '../../core/config/app_config.dart';
import '../models.dart';
import '../../core/config/backend_mode.dart';
import '../../core/config/supabase_client.dart';
import '../../data/providers.dart';
import '../../data/operational_read_context.dart';
import '../../data/repositories/operational_realtime_dependencies.dart';
import '../../data/repositories/financial_realtime_dependencies.dart';
import '../../data/repositories/supabase_financial_totals_reader.dart';
import '../../data/repositories/paged_financial_snapshot_reader.dart';
import '../../data/repositories/supabase_financial_snapshot_transport.dart';
import '../../data/repositories/supabase_passage_graph_reader.dart';
import '../../data/repositories/supabase_realtime.dart';
import '../../data/repositories/local_allocations_repository.dart';
import '../../data/repositories/local_check_in_repository.dart';
import '../../data/repositories/local_events_repository.dart';
import '../../data/repositories/local_invitations_repository.dart';
import '../../data/repositories/local_passages_repository.dart';
import '../../data/repositories/local_passengers_repository.dart';
import '../../data/repositories/local_receipts_repository.dart';
import '../../data/repositories/local_vehicles_repository.dart';
import '../../data/repositories/supabase_allocations_repository.dart';
import '../../data/repositories/supabase_activity_repository.dart';
import '../../data/repositories/supabase_auth_repository.dart';
import '../../data/repositories/supabase_check_in_repository.dart';
import '../../data/repositories/supabase_events_repository.dart';
import '../../data/repositories/supabase_invitations_repository.dart';
import '../../data/repositories/supabase_passages_repository.dart';
import '../../data/repositories/supabase_passengers_repository.dart';
import '../../data/repositories/supabase_receipts_repository.dart';
import '../../data/repositories/supabase_vehicles_repository.dart';
import '../../data/repositories/unavailable_events_repository.dart';
import '../../data/repositories/unavailable_operational_repositories.dart';
import 'allocations_repository.dart';
import 'operational_checkin_snapshot.dart';
import 'auth_repository.dart';
import 'check_in_repository.dart';
import 'events_repository.dart';
import 'invitations_repository.dart';
import 'local_auth_repository.dart';
import 'passages_repository.dart';
import 'passengers_repository.dart';
import 'receipts_repository.dart';
import 'vehicles_repository.dart';

/// Auth is selected by [authModeProvider], independently from operational
/// [backendModeProvider]. Enabling Supabase Auth does not switch event/passenger
/// repositories to remote.
final authRepositoryProvider = Provider<AuthRepository>((ref) {
  if (ref.watch(authModeProvider) == AuthMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client != null) {
      final repo = SupabaseAuthRepository(client);
      repo.bindAuthStateListener();
      ref.onDispose(repo.dispose);
      return repo;
    }
  }
  return LocalAuthRepository(ref.watch(localStoreProvider.notifier));
});

/// Convites seguem o modo de autenticação (não o backend operacional).
final invitationsRepositoryProvider = Provider<InvitationsRepository>((ref) {
  if (ref.watch(authModeProvider) == AuthMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client != null) return SupabaseInvitationsRepository(client);
  }
  return const LocalInvitationsRepository();
});

final eventsRepositoryProvider = Provider<EventsRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableEventsRepository();
    return SupabaseEventsRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
    );
  }
  return LocalEventsRepository(ref.watch(localStoreProvider));
});

/// Generation-bound read lease for the live SDK. Unavailable repositories
/// still fail closed; repository-only fixtures do not have an SDK client.
OperationalReadLease? _operationalLease(Ref ref, {String? eventId, String? paymentId, bool financial = false}) {
  if (ref.watch(backendModeProvider) != BackendMode.supabase ||
      ref.watch(supabaseClientProvider) == null) {
    return null;
  }
  final scope = ref.watch(operationalReadScopeProvider);
  if (scope == null) throw StateError('Ambiente operacional indisponível.');
  final lease = OperationalReadLease(scope, eventId: eventId, paymentId: paymentId, financial: financial);
  ref.onDispose(lease.dispose);
  return lease;
}

Stream<T> _watchOperational<T>(Ref ref, Stream<T> Function() open, {String? eventId, String? paymentId, bool financial = false}) {
  final lease = _operationalLease(ref, eventId: eventId, paymentId: paymentId, financial: financial);
  return lease == null ? open() : lease.watch(open);
}

Future<T> _readOperational<T>(Ref ref, Future<T> Function() load,
    {String? eventId, String? paymentId}) {
  final lease = _operationalLease(ref, eventId: eventId, paymentId: paymentId);
  return lease == null ? load() : lease.read(load);
}

/// The UI must not expose previous remote data during reload or error.
extension OperationalWidgetReads on WidgetRef {
  void invalidateOperationalPaymentAttachments(String id) {
    invalidate(remotePaymentAttachmentsSnapshotsProvider(id));
    invalidate(paymentAttachmentsProvider(id));
  }

  void invalidateOperationalEventDetail(String id) {
    invalidate(remoteEventDetailSnapshotsProvider(id));
    invalidate(eventDetailProvider(id));
  }

  void invalidateOperationalEventDays(String id) {
    invalidate(remoteEventDaysSnapshotsProvider(id));
    invalidate(eventDaysProvider(id));
  }

  AsyncValue<T> watchOperational<T>(ProviderListenable<AsyncValue<T>> provider) {
    final remote = watch(backendModeProvider) == BackendMode.supabase;
    final value = watch(provider);
    return remote ? withoutObsoleteOperationalData(value) : value;
  }

  AsyncValue<T> readOperational<T>(ProviderListenable<AsyncValue<T>> provider) {
    final remote = read(backendModeProvider) == BackendMode.supabase;
    final value = read(provider);
    return remote ? withoutObsoleteOperationalData(value) : value;
  }
}

/// Lista operacional de eventos. No modo local acompanha o [LocalAppStore];
/// no modo remoto lê só o repositório Supabase.
final eventsCatalogProvider = StreamProvider<List<TransportEvent>>((ref) {
  final repo = ref.watch(eventsRepositoryProvider);
  return _watchOperational(ref, () => repo.watchEvents());
});

// Keep the public FutureProvider contracts for existing screens and tests.
// A live remote projection replaces the former catalog comparison: day
// edits/deletes need not change the event row or its date range.
final remoteEventDetailSnapshotsProvider = StreamProvider.autoDispose
    .family<TransportEvent?, String>((ref, id) {
      final client = ref.watch(supabaseClientProvider);
      if (client == null) return Stream.error(StateError('Backend remoto indisponível.'));
      final repo = ref.watch(eventsRepositoryProvider);
      final hub = SupabaseRealtimeHub(client);
      ref.onDispose(() => unawaited(hub.dispose()));
      return distinctOperationalSnapshots(
        _watchOperational(ref, () => hub.watchSnapshots(
          OperationalRealtimeDependencies.detail,
          () => repo.getEvent(id), eventId: id,
        ), eventId: id),
        (event) => jsonEncode(event?.toJson()),
      );
    });

final remoteEventDaysSnapshotsProvider = StreamProvider.autoDispose
    .family<List<EventDay>, String>((ref, id) {
      final client = ref.watch(supabaseClientProvider);
      if (client == null) return Stream.error(StateError('Backend remoto indisponível.'));
      final repo = ref.watch(eventsRepositoryProvider);
      final hub = SupabaseRealtimeHub(client);
      ref.onDispose(() => unawaited(hub.dispose()));
      return distinctOperationalSnapshots(
        _watchOperational(ref, () => hub.watchSnapshots(
          OperationalRealtimeDependencies.days,
          () => repo.daysForEvent(id), eventId: id,
        ), eventId: id),
        (days) => jsonEncode(days.map((day) => day.toJson()).toList()),
      );
    });

FutureOr<T> operationalSnapshotValue<T>(AsyncValue<T> value, Future<T> Function() first) {
  if (value.isLoading) return first();
  if (value.hasError) Error.throwWithStackTrace(value.error!, value.stackTrace!);
  return value.requireValue;
}

final eventDetailProvider = FutureProvider.autoDispose
    .family<TransportEvent?, String>((ref, id) {
      if (ref.watch(backendModeProvider) == BackendMode.supabase &&
          ref.watch(supabaseClientProvider) != null) {
        final provider = remoteEventDetailSnapshotsProvider(id);
        return operationalSnapshotValue(ref.watch(provider), () => ref.watch(provider.future));
      }
      final repo = ref.watch(eventsRepositoryProvider);
      return _readOperational(ref, () => repo.getEvent(id), eventId: id);
    });

final eventDaysProvider = FutureProvider.autoDispose
    .family<List<EventDay>, String>((ref, id) {
      if (ref.watch(backendModeProvider) == BackendMode.supabase &&
          ref.watch(supabaseClientProvider) != null) {
        final provider = remoteEventDaysSnapshotsProvider(id);
        return operationalSnapshotValue(ref.watch(provider), () => ref.watch(provider.future));
      }
      final repo = ref.watch(eventsRepositoryProvider);
      return _readOperational(ref, () => repo.daysForEvent(id), eventId: id);
    });

final vehiclesRepositoryProvider = Provider<VehiclesRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableVehiclesRepository();
    return SupabaseVehiclesRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
    );
  }
  return LocalVehiclesRepository(ref.watch(localStoreProvider));
});

final eventVehiclesProvider = StreamProvider.autoDispose
    .family<List<Vehicle>, String>((ref, eventId) {
      final repo = ref.watch(vehiclesRepositoryProvider);
      return _watchOperational(ref, () => repo.watchVehicles(eventId), eventId: eventId);
    });

final passengersRepositoryProvider = Provider<PassengersRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailablePassengersRepository();
    return SupabasePassengersRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
    );
  }
  return LocalPassengersRepository(ref.watch(localStoreProvider));
});

final eventPassengersProvider = StreamProvider.autoDispose
    .family<List<Passenger>, String>((ref, eventId) {
      final repo = ref.watch(passengersRepositoryProvider);
      return _watchOperational(ref, () => repo.watchPassengers(eventId), eventId: eventId);
    });

/// Explicit, default-off release selection. Authorization stays in the
/// existing operational scope and the server on every request.
final financialSnapshotEnabledProvider = Provider<bool>(
  (ref) => AppConfig.financialSnapshotEnabled,
);

/// One adapter per provider container/client, shared by list and detail.
final financialSnapshotLoaderProvider = Provider<FinancialSnapshotLoader?>((ref) {
  if (!ref.watch(financialSnapshotEnabledProvider) ||
      ref.watch(backendModeProvider) != BackendMode.supabase) {
    return null;
  }
  final client = ref.watch(supabaseClientProvider);
  if (client == null) {
    throw StateError('Transporte financeiro remoto indisponível.');
  }
  return createSupabaseFinancialSnapshotReader(client).load;
});

final passagesRepositoryProvider = Provider<PassagesRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailablePassagesRepository();
    return SupabasePassagesRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
      snapshotLoader: ref.watch(financialSnapshotLoaderProvider),
    );
  }
  return LocalPassagesRepository(ref.watch(localStoreProvider));
});

/// One financial graph and its totals per event, session and selected scope.
/// Only the explicitly selected (or test-injected) transport enables this stream.
final eventTransactionalFinancialSnapshotProvider = StreamProvider.autoDispose
    .family<TransactionalFinancialRead, String>((ref, eventId) {
      final client = ref.watch(supabaseClientProvider);
      final repo = ref.watch(passagesRepositoryProvider);
      if (ref.watch(backendModeProvider) != BackendMode.supabase ||
          client == null || ref.watch(financialSnapshotLoaderProvider) == null ||
          repo is! SupabasePassagesRepository) {
        return Stream.error(StateError('Snapshot financeiro remoto indisponível.'));
      }
      final scope = ref.watch(operationalReadScopeProvider);
      if (scope == null) {
        return Stream.error(StateError('Ambiente financeiro indisponível.'));
      }
      final hub = SupabaseRealtimeHub(client);
      ref.onDispose(() => unawaited(hub.dispose()));
      return _watchOperational(ref, () => hub.watchSnapshots(
        FinancialRealtimeDependencies.passages,
        () => repo.loadFinancialSnapshot(eventId, pinnedScope: scope),
        eventId: eventId, discardOnSignal: true,
      ), eventId: eventId, financial: true);
    });

Stream<T> _financialSnapshotProjection<T>(Ref ref, String eventId,
    T Function(TransactionalFinancialRead) project) {
  final provider = eventTransactionalFinancialSnapshotProvider(eventId);
  final value = withoutObsoleteOperationalData(ref.watch(provider));
  if (value.isLoading) {
    return Stream.fromFuture(ref.watch(provider.future).then(project));
  }
  if (value.hasError) return Stream.error(value.error!, value.stackTrace!);
  return Stream.value(project(value.requireValue));
}

// Security-invoker view already deployed by the financial migration.
// No new publication, security-definer function or grant.
final eventFinancialTotalsProvider = StreamProvider.autoDispose
    .family<List<RemotePassageTotals>, String>((ref, eventId) {
      final client = ref.watch(supabaseClientProvider);
      if (ref.watch(backendModeProvider) != BackendMode.supabase || client == null) {
        return Stream.error(StateError('Resumo financeiro remoto indisponível.'));
      }
      if (ref.watch(financialSnapshotLoaderProvider) != null) {
        return _financialSnapshotProjection(ref, eventId, (snapshot) => snapshot.totals);
      }
      final scope = ref.watch(operationalReadScopeProvider);
      if (scope == null) {
        return Stream.error(StateError('Ambiente financeiro indisponível.'));
      }
      final hub = SupabaseRealtimeHub(client);
      ref.onDispose(() => unawaited(hub.dispose()));
      return distinctOperationalSnapshots(
        _watchOperational(ref, () => hub.watchSnapshots(
          FinancialRealtimeDependencies.summaries,
          () => loadSupabaseFinancialTotals(scope, eventId), eventId: eventId,
        ), eventId: eventId, financial: true),
        (items) => jsonEncode(items.map((item) =>
          [item.passageId, item.expectedCents, item.paidCents]).toList()),
      );
    });

final eventPassagesProvider = StreamProvider.autoDispose
    .family<List<PassageGroup>, String>((ref, eventId) {
      if (ref.watch(backendModeProvider) == BackendMode.supabase &&
          ref.watch(financialSnapshotLoaderProvider) != null) {
        return _financialSnapshotProjection(ref, eventId, (snapshot) => snapshot.groups);
      }
      final repo = ref.watch(passagesRepositoryProvider);
      return _watchOperational(ref, () => repo.watchPassages(eventId), eventId: eventId, financial: true);
    });

final allocationsRepositoryProvider = Provider<AllocationsRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableAllocationsRepository();
    return SupabaseAllocationsRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
    );
  }
  return LocalAllocationsRepository(ref.watch(localStoreProvider));
});

final eventAllocationsProvider = StreamProvider.autoDispose
    .family<List<Allocation>, String>((ref, eventId) {
      final repo = ref.watch(allocationsRepositoryProvider);
      return _watchOperational(ref, () => repo.watchForEvent(eventId), eventId: eventId);
    });

final checkInRepositoryProvider = Provider<CheckInRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableCheckInRepository();
    return SupabaseCheckInRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
    );
  }
  return LocalCheckInRepository(ref.watch(localStoreProvider));
});

final eventCheckInsProvider = StreamProvider.autoDispose.family<List<CheckInRecord>, String>((ref,eventId) {
  final repo = ref.watch(checkInRepositoryProvider);
      return _watchOperational(ref, () => repo.watchCheckIns(eventId), eventId: eventId);
});

/// Shared consumer projection, without opening another transport or expanding
/// RLS. The individual feeds retain their own authorized read leases.
final eventOperationalCheckInProvider = Provider.autoDispose
    .family<AsyncValue<OperationalCheckInSnapshot>, String>((ref, eventId) {
  final event = ref.watch(eventDetailProvider(eventId));
  final vehicles = ref.watch(eventVehiclesProvider(eventId));
  final passengers = ref.watch(eventPassengersProvider(eventId));
  final allocations = ref.watch(eventAllocationsProvider(eventId));
  final records = ref.watch(eventCheckInsProvider(eventId));
  if (ref.watch(backendModeProvider) == BackendMode.supabase &&
      ref.watch(supabaseClientProvider) != null) {
    try {
      final scope = ref.watch(operationalReadScopeProvider);
      if (scope == null) throw StateError('Ambiente operacional indisponível.');
      scope.check();
    } catch (error, stack) {
      return AsyncError<OperationalCheckInSnapshot>(error, stack);
    }
  }
  return combineOperationalCheckIn(eventId: eventId, event: event, vehicles: vehicles,
    passengers: passengers, allocations: allocations, records: records);
});

final receiptsRepositoryProvider = Provider<ReceiptsRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableReceiptsRepository();
    return SupabaseReceiptsRepository(client,
      readScope: () => ref.read(operationalReadScopeProvider),
    );
  }
  return LocalReceiptsRepository();
});

// Receipt metadata is deliberately not published to Realtime. Reconcile
// only the requested payment through its authenticated, scoped read.
final remotePaymentAttachmentsSnapshotsProvider = StreamProvider.autoDispose
    .family<List<RemoteReceiptAttachment>, String>((ref, paymentId) {
      final client = ref.watch(supabaseClientProvider);
      final repo = ref.watch(receiptsRepositoryProvider);
      if (client == null || repo is! RemoteReceiptAccess) {
        return Stream.error(StateError('Comprovantes remotos indisponíveis.'));
      }
      final hub = SupabaseRealtimeHub(client);
      ref.onDispose(() => unawaited(hub.dispose()));
      return distinctOperationalSnapshots(
        _watchOperational(ref, () => hub.watchSnapshots(
          FinancialRealtimeDependencies.attachments,
          () => (repo as RemoteReceiptAccess).listForPayment(paymentId),
        ), paymentId: paymentId),
        (items) => jsonEncode(items.map((item) => [
          item.id, item.paymentId, item.storagePath, item.fileName, item.mimeType,
        ]).toList()),
      );
    });

final paymentAttachmentsProvider = FutureProvider.autoDispose
    .family<List<RemoteReceiptAttachment>, String>((ref, paymentId) {
      final repo = ref.watch(receiptsRepositoryProvider);
      if (repo is! RemoteReceiptAccess) {
        throw StateError('Comprovantes remotos indisponíveis.');
      }
      if (ref.watch(backendModeProvider) == BackendMode.supabase &&
          ref.watch(supabaseClientProvider) != null) {
        final provider = remotePaymentAttachmentsSnapshotsProvider(paymentId);
        return operationalSnapshotValue(ref.watch(provider), () => ref.watch(provider.future));
      }
      return _readOperational(ref,
          () => (repo as RemoteReceiptAccess).listForPayment(paymentId), paymentId: paymentId);
    });

final eventActivityProvider=StreamProvider.autoDispose.family<List<ActivityEntry>,(String,int)>((ref,key){
  final client=ref.watch(supabaseClientProvider);
  if(ref.watch(backendModeProvider)!=BackendMode.supabase || client==null) {
    return Stream.error(StateError('Histórico remoto indisponível.'));
  }
  final repo = SupabaseActivityRepository(client,
    readScope: () => ref.read(operationalReadScopeProvider),
  );
  return _watchOperational(ref, () => repo.watch(key.$1,key.$2), eventId: key.$1);
});
