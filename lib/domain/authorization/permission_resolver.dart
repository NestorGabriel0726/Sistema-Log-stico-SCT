import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/sct_permission.dart';
import 'package:transport_logistics/domain/models.dart';

/// Resolução centralizada e fail-closed de permissões por ambiente/evento/veículo.
///
/// Não usa designação operacional (`Vehicle.captainPassengerId`) como prova de acesso.
class PermissionResolver {
  const PermissionResolver();

  /// Responde `can(permission, eventId, vehicleId?)`.
  bool can(
    AuthorizationContext ctx,
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
  }) {
    if (eventId.trim().isEmpty) return false;
    if (!ctx.hasValidSession) return false;

    if (ctx.isLocalDemo) {
      return _canLocalDemo(ctx, permission, vehicleId: vehicleId);
    }

    final eventCong = ctx.congregationOfEvent(eventId);
    if (eventCong == null || eventCong.isEmpty) return false;
    if (ctx.congregationId == null || ctx.congregationId != eventCong) {
      return false;
    }
    if (!ctx.isCongregationMember || !ctx.membershipActive) return false;

    // Explicit vehicle arguments must belong to this event, even for broad
    // roles. A null argument remains an event-level capability query.
    if (vehicleId != null && !ctx.vehicleBelongsToEvent(vehicleId, eventId)) {
      return false;
    }

    // Administrador do ambiente: controle total sem depender de event_staff.
    if (ctx.isEnvironmentAdmin) return true;

    final covering = ctx.assignmentsForEvent(eventId);
    if (covering.isEmpty) return false;

    // Etapa F: união de concessões por atribuição (não “maior perfil vence”).
    // Escopo de veículo permanece por atribuição — não globaliza frota.
    for (final a in covering) {
      if (_assignmentGrants(
        ctx,
        a,
        permission,
        eventId: eventId,
        vehicleId: vehicleId,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Check-in/out autenticado: operação + direção + veículo (eixos ortogonais).
  bool canOperateTripCheck(
    AuthorizationContext ctx, {
    required String eventId,
    required String vehicleId,
    required String direction,
    required TripCheckOperation operation,
  }) {
    final dir = direction.trim().toUpperCase();
    if (dir != 'OUTBOUND' &&
        dir != 'RETURN' &&
        dir != 'IDA' &&
        dir != 'VOLTA') {
      return false;
    }
    if (!ctx.isLocalDemo && !ctx.vehicleBelongsToEvent(vehicleId, eventId)) {
      return false;
    }
    return can(
      ctx,
      permissionForTripOperation(operation),
      eventId: eventId,
      vehicleId: vehicleId,
    );
  }

  /// Event switches apply to each contributing assignment, never to an
  /// unrelated role held by the same account.
  bool canOperateEnabledCheck(
    AuthorizationContext ctx,
    SctPermission permission, {
    required String eventId,
    required String vehicleId,
    required bool captainEnabled,
    required bool helperEnabled,
  }) {
    if (permission != SctPermission.performCheckIn &&
        permission != SctPermission.performCheckOut) return false;
    if (!can(ctx, permission, eventId: eventId, vehicleId: vehicleId)) {
      return false;
    }
    if (ctx.isLocalDemo || ctx.isEnvironmentAdmin) return true;
    return ctx.assignmentsForEvent(eventId).any((a) {
      if (a.role == EventAccessRole.busCaptain && !captainEnabled) return false;
      if (a.role == EventAccessRole.captainHelper && !helperEnabled) return false;
      return _assignmentGrants(ctx, a, permission,
          eventId: eventId, vehicleId: vehicleId);
    });
  }

  /// Desistência operacional em um veículo específico (espelha `mark_passenger_desisted`).
  ///
  /// Independente de [SctPermission.allocatePassengers] para Capitão e Ajudante
  /// de Capitão: autorizar desistência no veículo atribuído não concede permissão
  /// para alocar passageiros nem acesso global à frota.
  bool canMarkPassengerDesisted(
    AuthorizationContext ctx, {
    required String eventId,
    required String vehicleId,
  }) {
    final trimmedEvent = eventId.trim();
    final trimmedVehicle = vehicleId.trim();
    if (trimmedEvent.isEmpty || trimmedVehicle.isEmpty) return false;
    if (!ctx.hasValidSession) return false;

    if (ctx.isLocalDemo) {
      return _canMarkDesistedLocalDemo(ctx, vehicleId: trimmedVehicle);
    }

    final eventCong = ctx.congregationOfEvent(trimmedEvent);
    if (eventCong == null || eventCong.isEmpty) return false;
    if (ctx.congregationId == null || ctx.congregationId != eventCong) {
      return false;
    }
    if (!ctx.isCongregationMember || !ctx.membershipActive) return false;

    if (!ctx.vehicleBelongsToEvent(trimmedVehicle, trimmedEvent)) {
      return false;
    }

    if (ctx.isEnvironmentAdmin) return true;

    final covering = ctx.assignmentsForEvent(trimmedEvent);
    if (covering.isEmpty) return false;

    for (final a in covering) {
      if (!a.isActive) continue;
      switch (a.role) {
        case EventAccessRole.coordinator:
          return true;
        case EventAccessRole.coordinatorHelper:
          if (a.permissions[SctPermission.allocatePassengers] == true) {
            return true;
          }
        case EventAccessRole.busCaptain:
          if (a.authorizedVehicleIds.contains(trimmedVehicle)) {
            return true;
          }
        case EventAccessRole.captainHelper:
          final hasOperationalFlag =
              a.checkInAuthorized ||
              a.checkOutAuthorized ||
              a.permissions[SctPermission.performCheckIn] == true ||
              a.permissions[SctPermission.performCheckOut] == true;
          if (hasOperationalFlag &&
              a.authorizedVehicleIds.contains(trimmedVehicle)) {
            return true;
          }
      }
    }
    return false;
  }

  bool _canMarkDesistedLocalDemo(
    AuthorizationContext ctx, {
    required String vehicleId,
  }) {
    final roleName = ctx.localDemoRole;
    if (roleName == null) return false;
    final role = UserRole.values.cast<UserRole?>().firstWhere(
      (r) => r?.name == roleName,
      orElse: () => null,
    );
    if (role == null) return false;

    switch (role) {
      case UserRole.coordinator:
      case UserRole.coordinatorHelper:
        return true;
      case UserRole.captain:
        final assigned = ctx.localDemoAssignedVehicleId?.trim() ?? '';
        return assigned.isNotEmpty && assigned == vehicleId;
      case UserRole.captainHelper:
        return false;
    }
  }

  bool _assignmentGrants(
    AuthorizationContext ctx,
    AccessAssignment assignment,
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
  }) {
    if (!assignment.isActive) return false;
    switch (assignment.role) {
      case EventAccessRole.coordinator:
        return _coordinatorAllows(permission);
      case EventAccessRole.coordinatorHelper:
        return _coordinatorHelperAllows([assignment], permission);
      case EventAccessRole.busCaptain:
        return _busCaptainAllows(
          ctx,
          [assignment],
          permission,
          eventId: eventId,
          vehicleId: vehicleId,
        );
      case EventAccessRole.captainHelper:
        return _captainHelperAllows(
          ctx,
          [assignment],
          permission,
          eventId: eventId,
          vehicleId: vehicleId,
        );
    }
  }

  /// Indica se o ator pode atribuir [targetRole] no [eventId] (delegação).
  bool canAssignRole(
    AuthorizationContext ctx, {
    required String eventId,
    required EventAccessRole targetRole,
  }) {
    if (!ctx.hasValidSession) return false;
    if (ctx.isLocalDemo) {
      return ctx.localDemoRole == UserRole.coordinator.name;
    }
    final eventCong = ctx.congregationOfEvent(eventId);
    if (eventCong == null || ctx.congregationId != eventCong) return false;

    if (ctx.isEnvironmentAdmin) {
      return true;
    }

    // Coordenador só delega perfis subordinados nos eventos que coordena.
    if (!can(ctx, SctPermission.manageEventStaff, eventId: eventId)) {
      return false;
    }
    return switch (targetRole) {
      EventAccessRole.coordinator => false, // só Admin nomeia Coordenador
      EventAccessRole.coordinatorHelper ||
      EventAccessRole.busCaptain ||
      EventAccessRole.captainHelper => true,
    };
  }

  /// Impede auto-promoção / alteração da própria atribuição privilegiada.
  bool canModifyAssignmentOf(
    AuthorizationContext ctx, {
    required String targetUserId,
    required String eventId,
  }) {
    if (!ctx.hasValidSession) return false;
    if (ctx.userId != null && ctx.userId == targetUserId) return false;
    return canAssignRole(
      ctx,
      eventId: eventId,
      targetRole: EventAccessRole.coordinatorHelper,
    );
  }

  bool _coordinatorAllows(SctPermission permission) {
    // Coordenador: todas as permissões operacionais do evento; sem admin global.
    return permission != SctPermission.manageEventStaff
        ? true
        : true; // pode delegar subordinados
  }

  bool _coordinatorHelperAllows(
    List<AccessAssignment> covering,
    SctPermission permission,
  ) {
    // Leitura financeira e de passagens: sempre, independente das 10 flags.
    if (permission == SctPermission.viewFinancialData ||
        permission == SctPermission.viewReceipts ||
        permission == SctPermission.viewPassages ||
        permission == SctPermission.viewPassengerLists) {
      return true;
    }

    if (permission == SctPermission.manageEvent ||
        permission == SctPermission.manageEventStaff) {
      return false;
    }

    // União das flags concedidas nas atribuições cobrindo o evento.
    for (final a in covering.where(
      (x) => x.role == EventAccessRole.coordinatorHelper,
    )) {
      if (a.permissions[permission] == true) return true;
    }
    return false;
  }

  bool _busCaptainAllows(
    AuthorizationContext ctx,
    List<AccessAssignment> assignments,
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
  }) {
    if (permission == SctPermission.viewPassengerLists ||
        permission == SctPermission.exportLists ||
        permission == SctPermission.viewPassages) {
      return true;
    }

    if (permission == SctPermission.performCheckIn ||
        permission == SctPermission.performCheckOut) {
      // BUS_CAPTAIN sozinho não libera: exige vínculo explícito ao veículo.
      return _vehicleScopeValidated(
        ctx,
        assignments,
        eventId: eventId,
        vehicleId: vehicleId,
      );
    }

    return false;
  }

  bool _captainHelperAllows(
    AuthorizationContext ctx,
    List<AccessAssignment> assignments,
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
  }) {
    if (permission == SctPermission.viewPassengerLists ||
        permission == SctPermission.exportLists ||
        permission == SctPermission.viewPassages) {
      return true;
    }

    if (permission == SctPermission.performCheckIn ||
        permission == SctPermission.performCheckOut) {
      final flagsOk = assignments.any((a) {
        if (!a.isActive) return false;
        if (permission == SctPermission.performCheckIn) {
          return a.checkInAuthorized ||
              a.permissions[SctPermission.performCheckIn] == true;
        }
        return a.checkOutAuthorized ||
            a.permissions[SctPermission.performCheckOut] == true;
      });
      if (!flagsOk) return false;
      // Flag isolada NÃO libera: exige veículo autorizado e do evento.
      return _vehicleScopeValidated(
        ctx,
        assignments,
        eventId: eventId,
        vehicleId: vehicleId,
      );
    }

    return false;
  }

  /// Escopo por veículo: ID não vazio, listado na atribuição ativa e do evento.
  bool _vehicleScopeValidated(
    AuthorizationContext ctx,
    List<AccessAssignment> assignments, {
    required String eventId,
    String? vehicleId,
  }) {
    final id = vehicleId?.trim() ?? '';
    if (id.isEmpty) return false;
    // Sem mapa de veículos no contexto remoto → fail-closed (não confiar no cliente).
    if (!ctx.isLocalDemo) {
      if (!ctx.vehicleBelongsToEvent(id, eventId)) return false;
    }
    return assignments.any(
      (a) => a.isActive && a.authorizedVehicleIds.contains(id),
    );
  }

  bool _canLocalDemo(
    AuthorizationContext ctx,
    SctPermission permission, {
    String? vehicleId,
  }) {
    final roleName = ctx.localDemoRole;
    if (roleName == null) return false;
    final role = UserRole.values.cast<UserRole?>().firstWhere(
      (r) => r?.name == roleName,
      orElse: () => null,
    );
    if (role == null) return false;

    // Espelha AppUser getters locais sem misturar com papéis remotos.
    switch (role) {
      case UserRole.coordinator:
        return true;
      case UserRole.coordinatorHelper:
        if (permission == SctPermission.viewFinancialData ||
            permission == SctPermission.viewReceipts ||
            permission == SctPermission.viewPassages ||
            permission == SctPermission.viewPassengerLists) {
          return true;
        }
        // Demo local: helper de coordenador herda gates amplos do UserRole atual.
        return switch (permission) {
          SctPermission.registerPassages ||
          SctPermission.editPassages ||
          SctPermission.deletePassages ||
          SctPermission.createVehicles ||
          SctPermission.allocatePassengers ||
          SctPermission.exportLists ||
          SctPermission.performCheckIn ||
          SctPermission.performCheckOut ||
          SctPermission.designateCaptain ||
          SctPermission.designateHelper ||
          SctPermission.manageEvent => true,
          SctPermission.manageEventStaff => false,
          _ => false,
        };
      case UserRole.captain:
        if (permission == SctPermission.viewPassengerLists ||
            permission == SctPermission.exportLists ||
            permission == SctPermission.viewPassages) {
          return true;
        }
        if (permission == SctPermission.performCheckIn ||
            permission == SctPermission.performCheckOut) {
          // Demo local: espelha AppUser.assignedVehicleId (não é autorização remota).
          final assigned = ctx.localDemoAssignedVehicleId?.trim() ?? '';
          if (assigned.isEmpty) return false;
          if (vehicleId == null || vehicleId.trim().isEmpty) return false;
          return vehicleId.trim() == assigned;
        }
        return false;
      case UserRole.captainHelper:
        if (permission == SctPermission.viewPassengerLists ||
            permission == SctPermission.exportLists ||
            permission == SctPermission.viewPassages) {
          return true;
        }
        // Demo: check-in do ajudante continua gated pelo evento/UI no LocalAppStore.
        return false;
    }
  }
}

/// Serviço fino sobre [PermissionResolver] para providers futuros.
class AuthorizationService {
  AuthorizationService({this._resolver = const PermissionResolver()});

  final PermissionResolver _resolver;

  bool can(
    AuthorizationContext ctx,
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
  }) => _resolver.can(ctx, permission, eventId: eventId, vehicleId: vehicleId);

  bool canAssignRole(
    AuthorizationContext ctx, {
    required String eventId,
    required EventAccessRole targetRole,
  }) => _resolver.canAssignRole(ctx, eventId: eventId, targetRole: targetRole);

  bool canModifyAssignmentOf(
    AuthorizationContext ctx, {
    required String targetUserId,
    required String eventId,
  }) => _resolver.canModifyAssignmentOf(
    ctx,
    targetUserId: targetUserId,
    eventId: eventId,
  );

  bool canOperateTripCheck(
    AuthorizationContext ctx, {
    required String eventId,
    required String vehicleId,
    required String direction,
    required TripCheckOperation operation,
  }) => _resolver.canOperateTripCheck(
    ctx,
    eventId: eventId,
    vehicleId: vehicleId,
    direction: direction,
    operation: operation,
  );
}
