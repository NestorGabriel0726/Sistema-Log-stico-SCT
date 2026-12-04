import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/config/auth_mode.dart';
import '../core/config/backend_mode.dart';
import '../core/config/supabase_client.dart';
import '../domain/identity_models.dart';
import 'identity_providers.dart';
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
  });

  final SupabaseClient client;
  final String environmentId;
  final String userId;
  final Object stamp;
  final int generation;
  final Object owner;
  final bool Function() isCurrent;

  void check() {
    if (!isCurrent()) throw StateError('Contexto operacional alterado.');
  }

  @override
  bool operator ==(Object other) =>
      other is OperationalReadScope && identical(other.client, client) &&
      identical(other.owner, owner) &&
      other.environmentId == environmentId && other.userId == userId &&
      other.stamp == stamp && other.generation == generation;

  @override
  int get hashCode =>
      Object.hash(identityHashCode(client), identityHashCode(owner),
          environmentId, userId, stamp, generation);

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
  return OperationalReadScope(client: client, environmentId: environment,
      userId: user, stamp: stamp, generation: generation, owner: identity,
      isCurrent: () {
    final current = client.auth.currentSession;
    return SupabaseRealtimeHub.sessionStamp(current) == stamp &&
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

class OperationalReadLease {
  OperationalReadLease(this.scope, {this.eventId, this.paymentId});
  final OperationalReadScope scope;
  final String? eventId;
  final String? paymentId;
  bool _active = true;

  void dispose() => _active = false;

  void check() {
    if (!_active) throw StateError('Leitura operacional encerrada.');
    scope.check();
  }

  Future<void> _validate() async {
    check();
    if (eventId != null) await scope.requireEvent(eventId!);
    if (paymentId != null) await scope.requirePayment(paymentId!);
    check();
  }

  Future<T> read<T>(Future<T> Function() load) async {
    await _validate();
    final data = await load();
    await _validate();
    return data;
  }

  Stream<T> watch<T>(Stream<T> Function() open) async* {
    await _validate();
    await for (final data in open()) {
      await _validate();
      yield data;
    }
  }
}
