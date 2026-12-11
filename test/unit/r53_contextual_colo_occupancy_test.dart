import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  final start = DateTime(2027, 7, 10);
  final event = TransportEvent(
    id: 'r53', theme: 'Contextual seat', kind: EventKind.regionalConvention,
    lifecycle: EventLifecycle.open, startDate: start,
    endDate: DateTime(2027, 7, 11), dailyFareCents: 12345,
    minimumPayingAge: 6,
  );
  bool seat(PassengerCategory category, DateTime? birth, DateTime? date,
      int? minimum) => PassengerDomain.occupiesSeatInContext(
    category, birthDate: birth, eventDate: date, minimumPayingAge: minimum,
  );
  Passenger colo(DateTime? birth, {String eventId = 'r53'}) => Passenger(
    id: 'colo', eventId: eventId, passageId: 'family', name: 'Synthetic Colo',
    category: PassengerCategory.colo, birthDate: birth,
    responsiblePassengerId: 'guardian', dayIds: const ['d1','d2'],
  );

  for (final item in [
    (DateTime(2021, 7, 11), false, 'below; birthday on second day'),
    (DateTime(2021, 7, 10), true, 'equal'),
    (DateTime(2020, 7, 9), true, 'above'),
  ]) {
    test('R53 contextual seat ${item.$3}', () {
      final p = colo(item.$1);
      expect(p.occupiesSeatForEvent(event), item.$2);
      expect(p.isPayingForEvent(event), item.$2);
      expect(p.category, PassengerCategory.colo);
      expect(p.responsiblePassengerId, 'guardian');
      expect(p.needsResponsible, isTrue);
      final draft = PassengerDraft(name: p.name, category: p.category,
          birthDate: p.birthDate, responsiblePassengerId: p.responsiblePassengerId,
          dayIds: p.dayIds);
      expect(draft.occupiesSeatForEvent(event), item.$2);
      expect(draft.isPayingForEvent(event), item.$2);
    });
  }
  test('R53 zero fare does not waive a seat', () {
    final p = colo(DateTime(2021, 7, 10));
    expect(p.occupiesSeatForEvent(event.copyWith(dailyFareCents: 0)), isTrue);
  });
  test('R53 minimum zero; newborn occupies a seat', () {
    expect(colo(start).occupiesSeatForEvent(event.copyWith(minimumPayingAge: 0)), isTrue);
  });
  test('R53 changed threshold uses current event, not cached age', () {
    final p = colo(DateTime(2021, 7, 11));
    expect(p.occupiesSeatForEvent(event), isFalse);
    expect(p.occupiesSeatForEvent(event.copyWith(minimumPayingAge: 5)), isTrue);
  });
  test('R53 missing or invalid context never creates a false free seat', () {
    expect(seat(PassengerCategory.colo, null, start, 6), isTrue);
    expect(seat(PassengerCategory.colo, DateTime(2021, 7, 11), null, 6), isTrue);
    expect(seat(PassengerCategory.colo, DateTime(2021, 7, 11), start, null), isTrue);
    expect(seat(PassengerCategory.colo, DateTime(2021, 7, 11), start, -1), isTrue);
    expect(seat(PassengerCategory.colo, DateTime(2028, 1, 1), start, 6), isTrue);
    expect(colo(DateTime(2021, 7, 11)).occupiesSeatForEvent(null), isTrue);
  });
  test('R53 mismatched event cannot grant an exemption', () {
    expect(colo(DateTime(2021, 7, 11),eventId:'other').occupiesSeatForEvent(event), isTrue);
  });
  test('R53 adult minor student always occupy independently of context', () {
    for (final c in [PassengerCategory.adult,PassengerCategory.minor,PassengerCategory.student]) {
      expect(seat(c,null,null,null), isTrue);
    }
  });
  test('R53 leap birthday uses completed civil years', () {
    final birth = DateTime(2020, 2, 29);
    expect(seat(PassengerCategory.colo,birth,DateTime(2026,2,28),6), isFalse);
    expect(seat(PassengerCategory.colo,birth,DateTime(2026,3,1),6), isTrue);
  });
}
