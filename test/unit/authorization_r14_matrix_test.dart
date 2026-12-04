import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';

const resolver = PermissionResolver();
const event = 'event';
const bus = 'bus';
const otherBus = 'other-bus';
const otherEvent = 'other-event';
const externalEvent = 'external-event';

AccessAssignment grant(EventAccessRole role, {
  Map<SctPermission, bool> permissions = const {},
  List<String> vehicles = const [],
  bool checkIn = false,
  bool checkOut = false,
  String user = 'user',
  String congregation = 'a',
}) => AccessAssignment(
  id: role.name, userId: user, congregationId: congregation,
  role: role, scopeKind: AssignmentScopeKind.specificEvent,
  eventIds: const [event], permissions: permissions,
  authorizedVehicleIds: vehicles, checkInAuthorized: checkIn,
  checkOutAuthorized: checkOut,
);

AuthorizationContext context({
  bool admin = false,
  bool active = true,
  List<AccessAssignment> grants = const [],
}) => AuthorizationContext(
  userId: 'user', congregationId: 'a',
  isCongregationMember: true, membershipActive: active,
  isEnvironmentAdmin: admin, assignments: grants,
  eventCongregationIds: const {event: 'a', otherEvent: 'a', externalEvent: 'b'},
  vehicleEventIds: const {bus: event, otherBus: event, 'wrong-bus': otherEvent,
    'external-bus': externalEvent},
);

void main() {
  const financial = {
    SctPermission.viewPassages, SctPermission.viewPassengerLists,
    SctPermission.viewFinancialData, SctPermission.viewReceipts,
  };
  const lists = {
    SctPermission.viewPassages, SctPermission.viewPassengerLists,
    SctPermission.exportLists,
  };
  const delegated = {
    SctPermission.registerPassages, SctPermission.allocatePassengers,
    SctPermission.performCheckIn,
  };
  final coordinator = grant(EventAccessRole.coordinator);
  final helper = grant(EventAccessRole.coordinatorHelper,
      permissions: {for (final p in coordinatorHelperOperationalPermissions)
        p: delegated.contains(p)});
  final captain = grant(EventAccessRole.busCaptain, vehicles: const [bus]);
  final captainHelper = grant(EventAccessRole.captainHelper,
      vehicles: const [bus], checkOut: true);
  final all = SctPermission.values.toSet();

  final matrix = <String, (AuthorizationContext, Set<SctPermission>, bool, bool, bool)>{
    'admin': (context(admin: true), all, true, true, true),
    'coordinator': (context(grants: [coordinator]), all, true, true, true),
    'coordinator_helper': (context(grants: [helper]), {...financial, ...delegated}, true, false, false),
    'captain': (context(grants: [captain]), {...lists, SctPermission.performCheckIn, SctPermission.performCheckOut}, false, false, false),
    'captain_helper': (context(grants: [captainHelper]), {...lists, SctPermission.performCheckOut}, false, false, false),
    'member': (context(), {}, false, false, false),
  };

  for (final entry in matrix.entries) {
    test('R1.4 matrix ${entry.key} across permissions, events and vehicles', () {
      final (ctx, allowed, finance, payments, delegate) = entry.value;
      final access = EventEffectiveAccess(eventId: event,
        loadState: AuthorizationLoadState.ready, isRemote: true,
        context: ctx, resolver: resolver);
      for (final p in SctPermission.values) {
        expect(access.can(p, vehicleId: bus), allowed.contains(p), reason: p.name);
        expect(resolver.can(ctx, p, eventId: externalEvent), isFalse,
          reason: 'external ${p.name}');
        expect(resolver.can(ctx, p, eventId: otherEvent), ctx.isEnvironmentAdmin,
          reason: 'unassigned ${p.name}');
        expect(access.can(p, vehicleId: 'wrong-bus'), isFalse);
        expect(access.can(p, vehicleId: 'external-bus'), isFalse);
      }
      expect(access.canReadPassageRecords, finance);
      for (final vehicle in [bus, otherBus]) {
        expect(access.canViewVehicleList(vehicle), entry.key != 'member');
        expect(access.canExportVehicleList(vehicle),
            allowed.contains(SctPermission.exportLists));
      }
      expect(access.canViewVehicleList('wrong-bus'), isFalse);
      expect(access.canExportVehicleList('external-bus'), isFalse);
      expect(access.canViewFinancialData, finance);
      expect(access.canViewReceipts, finance);
      expect(access.canManagePayments, payments);
      expect(resolver.canAssignRole(ctx, eventId: event,
        targetRole: EventAccessRole.coordinatorHelper), delegate);
      expect(resolver.canAssignRole(ctx, eventId: event,
        targetRole: EventAccessRole.coordinator), ctx.isEnvironmentAdmin);
      expect(resolver.canModifyAssignmentOf(ctx, eventId: event,
        targetUserId: 'user'), isFalse);
      expect(resolver.canModifyAssignmentOf(ctx, eventId: externalEvent,
        targetUserId: 'someone'), isFalse);
      for (final direction in ['OUTBOUND', 'RETURN']) {
        for (final op in TripCheckOperation.values) {
          final p = permissionForTripOperation(op);
          expect(resolver.canOperateTripCheck(ctx, eventId: event,
            vehicleId: bus, direction: direction, operation: op), allowed.contains(p));
          final broad = entry.key == 'admin' || entry.key == 'coordinator' ||
            (entry.key == 'coordinator_helper' && op == TripCheckOperation.checkIn);
          expect(resolver.canOperateTripCheck(ctx, eventId: event,
            vehicleId: otherBus, direction: direction, operation: op), broad);
          expect(resolver.canOperateTripCheck(ctx, eventId: event,
            vehicleId: 'wrong-bus', direction: direction, operation: op), isFalse);
        }
      }
    });
  }

  test('R1.4 independent mixed-role grants and selective revocation', () {
    for (final assignments in [[captain, helper], [helper, captain]]) {
      final ctx = context(grants: assignments);
      expect(resolver.can(ctx, SctPermission.viewFinancialData, eventId: event), isTrue);
      expect(resolver.can(ctx, SctPermission.viewReceipts, eventId: event), isTrue);
      expect(resolver.can(ctx, SctPermission.performCheckIn, eventId: event, vehicleId: otherBus), isTrue);
      expect(resolver.can(ctx, SctPermission.performCheckOut, eventId: event, vehicleId: otherBus), isFalse);
      expect(resolver.can(ctx, SctPermission.performCheckOut, eventId: event, vehicleId: bus), isTrue);
    }
    final revoked = context(grants: [captain, helper.copyWith(revokedAt: DateTime.utc(2026))]);
    expect(resolver.can(revoked, SctPermission.viewFinancialData, eventId: event), isFalse);
    expect(resolver.can(revoked, SctPermission.performCheckIn, eventId: event, vehicleId: otherBus), isFalse);
    expect(resolver.can(revoked, SctPermission.performCheckOut, eventId: event, vehicleId: bus), isTrue);
    final remaining = context(grants: [helper, captain.copyWith(revokedAt: DateTime.utc(2026))]);
    expect(resolver.can(remaining, SctPermission.viewFinancialData, eventId: event), isTrue);
    expect(resolver.can(remaining, SctPermission.performCheckOut, eventId: event, vehicleId: bus), isFalse);
  });

  test('R1.4 event switches gate each qualifying check assignment', () {
    final split = context(grants: [
      grant(EventAccessRole.busCaptain, vehicles: const [otherBus]),
      captainHelper,
    ]);
    final mixed = context(grants: [captain, helper]);
    bool enabled(AuthorizationContext ctx, SctPermission permission,
        String vehicle, bool captainOn, bool helperOn) =>
        resolver.canOperateEnabledCheck(ctx, permission,
          eventId: event, vehicleId: vehicle,
          captainEnabled: captainOn, helperEnabled: helperOn);
    const checkIn = SctPermission.performCheckIn;
    const checkOut = SctPermission.performCheckOut;
    expect(enabled(split, checkOut, bus, true, false), isFalse);
    expect(enabled(split, checkOut, otherBus, true, false), isTrue);
    expect(enabled(split, checkOut, bus, false, true), isTrue);
    expect(enabled(split, checkOut, otherBus, false, true), isFalse);
    expect(enabled(split, checkIn, bus, false, true), isFalse);
    expect(enabled(split, checkOut, bus, false, false), isFalse);
    expect(enabled(mixed, checkIn, bus, false, false), isTrue);
    expect(enabled(mixed, checkIn, otherBus, false, false), isTrue);
    expect(enabled(mixed, checkOut, bus, false, false), isFalse);
    expect(enabled(mixed, checkOut, bus, true, false), isTrue);
    expect(enabled(mixed, checkOut, otherBus, true, true), isFalse);
    expect(enabled(context(admin: true), checkOut, bus, false, false), isTrue);
    expect(enabled(context(grants: [coordinator]), checkIn, bus, false, false), isTrue);
    expect(enabled(context(admin: true), checkOut, 'wrong-bus', true, true), isFalse);
    expect(enabled(context(admin: true, active: false), checkOut, bus, true, true), isFalse);
  });

  test('R1.4 stale, foreign and revoked assignments cannot grant authority', () {
    final invalid = [
      context(admin: true, active: false, grants: [coordinator]),
      context(grants: [grant(EventAccessRole.coordinator, user: 'someone')]),
      context(grants: [grant(EventAccessRole.coordinator, congregation: 'b')]),
      context(grants: [coordinator.copyWith(revokedAt: DateTime.utc(2026))]),
    ];
    for (final ctx in invalid) {
      for (final p in SctPermission.values) {
        expect(resolver.can(ctx, p, eventId: event, vehicleId: bus), isFalse);
      }
      expect(resolver.canAssignRole(ctx, eventId: event,
        targetRole: EventAccessRole.coordinatorHelper), isFalse);
      expect(resolver.canModifyAssignmentOf(ctx, eventId: event,
        targetUserId: 'someone'), isFalse);
    }
  });
}
