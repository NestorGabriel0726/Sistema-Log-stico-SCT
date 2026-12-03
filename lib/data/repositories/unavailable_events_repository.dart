import '../../domain/models.dart';
import '../../domain/repositories/events_repository.dart';

/// Leitura operacional remota pedida sem cliente Supabase utilizável.
/// Não devolve dados do [LocalAppStore].
class UnavailableEventsRepository implements EventsRepository {
  const UnavailableEventsRepository([
    this.message =
        'A listagem remota de eventos foi solicitada, mas o cliente '
        'Supabase não está disponível. Os dados locais não foram usados.',
  ]);

  final String message;

  @override
  Future<List<TransportEvent>> listEvents({bool includeDeleted = false}) {
    return Future.error(StateError(message));
  }

  @override
  Stream<List<TransportEvent>> watchEvents({bool includeDeleted = false}) {
    return Stream.error(StateError(message));
  }

  @override
  Future<TransportEvent?> getEvent(String id, {bool includeDeleted = false}) {
    return Future.error(StateError(message));
  }

  @override
  Future<List<EventDay>> daysForEvent(String eventId) {
    return Future.error(StateError(message));
  }

  @override
  Future<StoreResult> createEvent({
    required String theme,
    required EventKind kind,
    required DateTime start,
    required DateTime end,
    required int dailyFareCents,
    int minimumPayingAge = 6,
    DateTime? passageDeadline,
    DateTime? preliminaryListDeadline,
    DateTime? finalListDeadline,
  }) async {
    return StoreResult.error(message);
  }

  @override
  Future<StoreResult> updateEvent(TransportEvent event) async {
    return StoreResult.error(message);
  }

  @override
  Future<EventDeletionImpact> describeDeletionImpact(String eventId) {
    return Future.error(StateError(message));
  }

  @override
  Future<StoreResult> deleteEvent(String id, {bool confirmed = false}) async {
    return StoreResult.error(message);
  }

  @override
  Future<List<EventStaffMember>> getEventTeam(String eventId) {
    return Future.error(StateError(message));
  }

  @override
  Future<StoreResult> updateStaffPermissions(
    String eventId,
    String userId,
    Map<String, bool> permissions,
  ) async {
    return StoreResult.error(message);
  }

  @override
  Future<StoreResult> removeEventStaff(String eventId, String userId) async {
    return StoreResult.error(message);
  }

  @override
  Future<StoreResult> updateCheckInSettings({
    required String eventId,
    required bool captainCheckinEnabled,
    required bool helperCheckinEnabled,
  }) async {
    return StoreResult.error(message);
  }
}
