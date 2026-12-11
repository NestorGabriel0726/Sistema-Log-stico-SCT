import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/config/auth_mode.dart';
import '../core/config/backend_mode.dart';
import '../core/config/supabase_client.dart';
import '../domain/identity_models.dart';
import 'identity_providers.dart';
import 'authorization_providers.dart';
import 'repositories/supabase_realtime.dart';

/// Explicit selection only. Membership and JWT correlation are separate from
/// authorization: the server still enforces RLS on every query.
String? selectedOperationalEnvironment(
  IdentitySession session,
  Object? sdkStamp, {
  required bool switching,
}) {
  final account = session.account;
  final selected = session.selectedEnvironment;
  if (switching || session.restoring || account == null || sdkStamp == null ||
      session.authSessionStamp != sdkStamp || selected == null ||
      !selected.isActive || selected.environmentId.trim().isEmpty ||
      !session.memberships.any((m) =>
          m.environmentId == selected.environmentId && m.isActive)) {
    return null;
  }
  return selected.environmentId;
}

class OperationalReadScope {
  const OperationalReadScope({
    required this.client,
    required this.environmentId,
    required this.userId,
    required this.stamp,
    required this.generation,
    required this.owner,
    required this.isCurrent,
    this.authority,
  });

  final SupabaseClient client;
  final String environmentId;
  final String userId;
  final Object stamp;
  final int generation;
  final Object owner;
  final bool Function() isCurrent;
  final OperationalAuthorityEpoch? authority;

  void check() {
    if (!isCurrent() || authority?.isCurrent == false) throw StateError('Contexto operacional alterado.');
  }

  @override
  bool operator ==(Object other) =>
      other is OperationalReadScope && identical(other.client, client) &&
      identical(other.owner, owner) &&
      other.environmentId == environmentId && other.userId == userId &&
      other.stamp == stamp && other.generation == generation && other.authority == authority;

  @override
  int get hashCode =>
      Object.hash(identityHashCode(client), identityHashCode(owner),
          environmentId, userId, stamp, generation, authority);

  Future<void> requireEvent(String eventId) async {
    check();
    final row = await client.from('events').select('id,congregation_id')
        .eq('id', eventId).eq('congregation_id', environmentId).maybeSingle();
    check();
    if (row == null || row['id'] != eventId ||
        row['congregation_id'] != environmentId) {
      throw StateError('Evento indisponível no ambiente selecionado.');
    }
  }

  Future<void> requireFinance(String eventId) async {
    await requireEvent(eventId);
    final allowed = await client.rpc('has_event_permission', params: {
      'p_event_id': eventId, 'p_permission': 'view_financial_data',
    });
    check();
    if (allowed != true) {
      throw StateError('Leitura financeira não autorizada.');
    }
  }

  Future<void> requirePayment(String paymentId, {String? eventId}) async {
    check();
    final row = await client.from('payments')
        .select('id,passages!inner(events!inner(id,congregation_id))')
        .eq('id', paymentId)
        .eq('passages.events.congregation_id', environmentId).maybeSingle();
    check();
    final passage = row?['passages'];
    final event = passage is Map ? passage['events'] : null;
    if (row == null || row['id'] != paymentId || event is! Map ||
        event['congregation_id'] != environmentId ||
        (eventId != null && event['id'] != eventId)) {
      throw StateError('Pagamento indisponível no ambiente selecionado.');
    }
  }
}

final operationalReadScopeProvider = Provider<OperationalReadScope?>((ref) {
  if (ref.watch(backendModeProvider) != BackendMode.supabase ||
      ref.watch(authModeProvider) != AuthMode.supabase) {
    return null;
  }
  final client = ref.watch(supabaseClientProvider);
  if (client == null) return null;
  final identity = ref.watch(identitySessionControllerProvider);
  final sdk = client.auth.currentSession;
  final stamp = SupabaseRealtimeHub.sessionStamp(sdk);
  final subscription = client.auth.onAuthStateChange.listen((state) {
    if (SupabaseRealtimeHub.sessionStamp(state.session) != stamp ||
        state.event == AuthChangeEvent.signedOut) {
      ref.invalidateSelf();
    }
  }, onError: (Object _, StackTrace __) { ref.invalidateSelf(); });
  ref.onDispose(() { unawaited(subscription.cancel()); });
  final environment = selectedOperationalEnvironment(identity.session, stamp,
      switching: identity.selectingEnvironment);
  final user = identity.session.account?.id;
  final generation = identity.environmentGeneration;
  if (environment == null || user == null || sdk?.user.id != user ||
      stamp == null) {
    return null;
  }
  final authority = ref.watch(operationalAuthorityEpochProvider);
  final context = ref.read(authorizationContextProvider);
  if (authority == null || !authority.isCurrent || context.userId != user ||
      context.congregationId != environment) {
    return null;
  }
  return OperationalReadScope(client: client, environmentId: environment,
      userId: user, stamp: stamp, generation: generation, owner: identity, authority: authority,
      isCurrent: () {
    final current = client.auth.currentSession;
    return authority.isCurrent && SupabaseRealtimeHub.sessionStamp(current) == stamp &&
        current?.user.id == user && identity.session.account?.id == user &&
        identity.environmentGeneration == generation &&
        selectedOperationalEnvironment(identity.session, stamp,
            switching: identity.selectingEnvironment) == environment;
  });
});

/// The presentation boundary must never expose a previous AsyncValue on
/// remote loading or error. Keep normal local/demo semantics.
AsyncValue<T> withoutObsoleteOperationalData<T>(AsyncValue<T> value) {
  if (value.isLoading) return AsyncLoading<T>();
  if (value.hasError) return AsyncError<T>(value.error!, value.stackTrace!);
  return value;
}

/// Shared R4 ready predicate: clean AsyncValue + living authority correlated
/// to the scope that originated the data (+ optional expected-value match).
/// Used by R44 barriers and unit proofs alike.
bool operationalAsyncBarrierReady<T>(
  AsyncValue<T> value, {
  bool Function()? authorityCurrent,
  OperationalReadScope? scope,
  String? expectedUserId,
  String? expectedEnvironmentId,
  Object? expectedStamp,
  int? expectedGeneration,
  Object? expectedOwner,
  bool Function(T value)? matchesExpected,
}) {
  final clean = withoutObsoleteOperationalData(value);
  if (!clean.hasValue || clean.isLoading || clean.hasError) return false;
  if (scope != null) {
    if (!scope.isCurrent()) return false;
    if (scope.authority?.isCurrent == false) return false;
    if (expectedUserId != null && scope.userId != expectedUserId) return false;
    if (expectedEnvironmentId != null &&
        scope.environmentId != expectedEnvironmentId) {
      return false;
    }
    if (expectedStamp != null && scope.stamp != expectedStamp) return false;
    if (expectedGeneration != null && scope.generation != expectedGeneration) {
      return false;
    }
    if (expectedOwner != null && !identical(scope.owner, expectedOwner)) {
      return false;
    }
  } else if (authorityCurrent != null) {
    if (!authorityCurrent()) return false;
  } else {
    return false;
  }
  if (matchesExpected != null && !matchesExpected(clean.requireValue)) {
    return false;
  }
  return true;
}

/// A fixed-origin provider barrier compares the lease that started the read
/// with the current lease, rather than comparing current fields to themselves.
bool operationalScopedBarrierReady<T>(
  AsyncValue<T> value, {
  required OperationalReadScope origin,
  required OperationalReadScope? current,
  bool Function(T value)? matchesExpected,
}) {
  if (current == null || current != origin || !current.isCurrent() ||
      current.authority?.isCurrent == false) return false;
  return operationalAsyncBarrierReady(value, scope: origin,
    matchesExpected: matchesExpected);
}

class OperationalReadLease {
  OperationalReadLease(this.scope, {this.eventId, this.paymentId, this.financial = false});
  final OperationalReadScope scope;
  final String? eventId;
  final String? paymentId;
  final bool financial;
  bool _active = true;
  final _stops = <void Function()>{};

  void dispose() {
    _active = false;
    for (final stop in List.of(_stops)) { stop(); }
    _stops.clear();
  }

  void check() {
    if (!_active) throw StateError('Leitura operacional encerrada.');
    scope.check();
  }

  Future<void> _validate() async {
    check();
    if (financial) {
      if (eventId == null) throw StateError('Evento financeiro indisponível.');
      await scope.requireFinance(eventId!);
    } else if (eventId != null) {
      await scope.requireEvent(eventId!);
    }
    if (paymentId != null) await scope.requirePayment(paymentId!);
    check();
  }

  Future<T> read<T>(Future<T> Function() load) async {
    await _validate();
    final data = await load();
    await _validate();
    return data;
  }

  Stream<T> watch<T>(Stream<T> Function() open) => watchRecoveringScopedStream(
    open: open, validate: _validate,
    isCurrent: () => _active && scope.isCurrent(),
    registerStop: _stops.add, unregisterStop: _stops.remove,
  );
}


/// A transient validation or snapshot error must not terminate a Riverpod
/// stream forever. Revalidate before opening and before publishing each data
/// item. Never reopen an obsolete environment lease.
Stream<T> watchRecoveringScopedStream<T>({
  required Stream<T> Function() open,
  required Future<void> Function() validate,
  required bool Function() isCurrent,
  required void Function(void Function()) registerStop,
  required void Function(void Function()) unregisterStop,
  Duration retryInterval = const Duration(seconds: 10),
  Duration validationTimeout = const Duration(seconds: 25),
}) {
  late final StreamController<T> controller;
  StreamSubscription<T>? source;
  Timer? retry;
  var stopped = false;

  void stop() {
    if (stopped) return;
    stopped = true;
    retry?.cancel();
    unawaited(source?.cancel());
    unregisterStop(stop);
    unawaited(controller.close());
  }

  bool current() {
    if (stopped) return false;
    if (!isCurrent()) {
      controller.addError(StateError('Contexto operacional alterado.'));
      stop();
      return false;
    }
    return true;
  }

  Future<void> checkedValidation() async {
    if (!current()) throw StateError('Contexto operacional alterado.');
    await validate().timeout(validationTimeout);
    if (!current()) throw StateError('Contexto operacional alterado.');
  }

  late Future<void> Function() connect;
  void schedule() {
    if (!current() || retry != null) return;
    retry = Timer(retryInterval, () {
      retry = null;
      unawaited(connect());
    });
  }

  connect = () async {
    if (!current()) return;
    try {
      await checkedValidation();
      if (!current()) return;
      source = open().asyncMap((data) async {
        await checkedValidation();
        return data;
      }).listen((data) {
        if (current()) controller.add(data);
      }, onError: (Object error, StackTrace stack) {
        if (current()) controller.addError(error, stack);
      }, onDone: () {
        source = null;
        if (current()) {
          controller.addError(StateError('Sincronização remota interrompida.'));
          schedule();
        }
      });
    } catch (error, stack) {
      if (current()) {
        controller.addError(error, stack);
        schedule();
      }
    }
  };
  controller = StreamController<T>(
    onListen: () {
      registerStop(stop);
      unawaited(connect());
    },
    onCancel: stop,
  );
  return controller.stream.where((_) => !stopped && isCurrent());
}
