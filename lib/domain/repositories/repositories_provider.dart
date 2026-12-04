import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/auth_mode.dart';
import '../models.dart';
import '../../core/config/backend_mode.dart';
import '../../core/config/supabase_client.dart';
import '../../data/providers.dart';
import '../../data/operational_read_context.dart';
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
      return repo;
    }
  }
  return LocalAuthRepository(ref.watch(localStoreProvider));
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

/// Lista operacional de eventos. No modo local acompanha o [LocalAppStore];
/// no modo remoto lê só o repositório Supabase.
final eventsCatalogProvider = StreamProvider<List<TransportEvent>>((ref) {
  return ref.watch(eventsRepositoryProvider).watchEvents();
});

final eventDetailProvider = FutureProvider.autoDispose
    .family<TransportEvent?, String>((ref, id) {
      if (ref.watch(backendModeProvider)==BackendMode.supabase &&
          ref.watch(supabaseClientProvider)!=null) {
        ref.listen(eventsCatalogProvider,(previous,next) {
          final before=previous?.valueOrNull?.where((e)=>e.id==id).firstOrNull;
          final after=next.valueOrNull?.where((e)=>e.id==id).firstOrNull;
          if (next.hasError || (next.hasValue && jsonEncode(before?.toJson())!=jsonEncode(after?.toJson()))) {
            ref.invalidateSelf();
          }
        });
      }
      return ref.watch(eventsRepositoryProvider).getEvent(id);
    });

final eventDaysProvider = FutureProvider.autoDispose
    .family<List<EventDay>, String>((ref, id) {
      if (ref.watch(backendModeProvider)==BackendMode.supabase &&
          ref.watch(supabaseClientProvider)!=null) {
        ref.listen(eventsCatalogProvider,(previous,next) {
          final before=previous?.valueOrNull?.where((e)=>e.id==id).firstOrNull;
          final after=next.valueOrNull?.where((e)=>e.id==id).firstOrNull;
          if (next.hasError || (next.hasValue &&
              (before?.startDate!=after?.startDate || before?.endDate!=after?.endDate))) {
            ref.invalidateSelf();
          }
        });
      }
      return ref.watch(eventsRepositoryProvider).daysForEvent(id);
    });

final vehiclesRepositoryProvider = Provider<VehiclesRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableVehiclesRepository();
    return SupabaseVehiclesRepository(client);
  }
  return LocalVehiclesRepository(ref.watch(localStoreProvider));
});

final eventVehiclesProvider = StreamProvider.autoDispose
    .family<List<Vehicle>, String>((ref, eventId) {
      return ref.watch(vehiclesRepositoryProvider).watchVehicles(eventId);
    });

final passengersRepositoryProvider = Provider<PassengersRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailablePassengersRepository();
    return SupabasePassengersRepository(client);
  }
  return LocalPassengersRepository(ref.watch(localStoreProvider));
});

final eventPassengersProvider = StreamProvider.autoDispose
    .family<List<Passenger>, String>((ref, eventId) {
      return ref.watch(passengersRepositoryProvider).watchPassengers(eventId);
    });

final passagesRepositoryProvider = Provider<PassagesRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailablePassagesRepository();
    return SupabasePassagesRepository(client);
  }
  return LocalPassagesRepository(ref.watch(localStoreProvider));
});

final eventPassagesProvider = StreamProvider.autoDispose
    .family<List<PassageGroup>, String>((ref, eventId) {
      return ref.watch(passagesRepositoryProvider).watchPassages(eventId);
    });

final allocationsRepositoryProvider = Provider<AllocationsRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableAllocationsRepository();
    return SupabaseAllocationsRepository(client);
  }
  return LocalAllocationsRepository(ref.watch(localStoreProvider));
});

final eventAllocationsProvider = StreamProvider.autoDispose
    .family<List<Allocation>, String>((ref, eventId) {
      return ref.watch(allocationsRepositoryProvider).watchForEvent(eventId);
    });

final checkInRepositoryProvider = Provider<CheckInRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableCheckInRepository();
    return SupabaseCheckInRepository(client);
  }
  return LocalCheckInRepository(ref.watch(localStoreProvider));
});

final eventCheckInsProvider = StreamProvider.autoDispose.family<List<CheckInRecord>, String>((ref,eventId) {
  return ref.watch(checkInRepositoryProvider).watchCheckIns(eventId);
});

final receiptsRepositoryProvider = Provider<ReceiptsRepository>((ref) {
  if (ref.watch(backendModeProvider) == BackendMode.supabase) {
    final client = ref.watch(supabaseClientProvider);
    if (client == null) return const UnavailableReceiptsRepository();
    return SupabaseReceiptsRepository(client);
  }
  return LocalReceiptsRepository();
});

final paymentAttachmentsProvider=FutureProvider.autoDispose.family<List<RemoteReceiptAttachment>,String>((ref,paymentId) {
  final repo=ref.watch(receiptsRepositoryProvider);
  if(repo is! RemoteReceiptAccess) throw StateError('Comprovantes remotos indisponíveis.');
  return (repo as RemoteReceiptAccess).listForPayment(paymentId);
});

final eventActivityProvider=StreamProvider.autoDispose.family<List<ActivityEntry>,(String,int)>((ref,key){
  final client=ref.watch(supabaseClientProvider);
  if(ref.watch(backendModeProvider)!=BackendMode.supabase || client==null) {
    return Stream.error(StateError('Histórico remoto indisponível.'));
  }
  return SupabaseActivityRepository(client).watch(key.$1,key.$2);
});
