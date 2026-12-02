/// Permissões atômicas do SCT (alinhadas aos códigos SQL quando aplicável).
enum SctPermission {
  /// Leitura de passagens do evento.
  viewPassages,

  /// Leitura financeira detalhada (sempre true para Ajudante do Coordenador).
  viewFinancialData,

  /// Leitura de comprovantes.
  viewReceipts,

  /// Listas de passageiros (todos os veículos do evento).
  viewPassengerLists,

  registerPassages,
  editPassages,
  deletePassages,
  createVehicles,
  allocatePassengers,
  exportLists,
  performCheckIn,
  performCheckOut,
  designateCaptain,
  designateHelper,

  /// Administração do evento (datas, configurações).
  manageEvent,

  /// Gerenciar equipe/perfis do evento (delegação).
  manageEventStaff,
}

extension SctPermissionSql on SctPermission {
  /// Código persistido em `event_staff_permissions` / `access_assignment_permissions`.
  String get sqlCode => switch (this) {
    SctPermission.viewPassages => 'view_passages',
    SctPermission.viewFinancialData => 'view_financial_data',
    SctPermission.viewReceipts => 'view_receipts',
    SctPermission.viewPassengerLists => 'view_passenger_lists',
    SctPermission.registerPassages => 'register_passages',
    SctPermission.editPassages => 'edit_passages',
    SctPermission.deletePassages => 'delete_passages',
    SctPermission.createVehicles => 'create_vehicles',
    SctPermission.allocatePassengers => 'allocate_passengers',
    SctPermission.exportLists => 'export_data',
    SctPermission.performCheckIn => 'perform_checkin',
    SctPermission.performCheckOut => 'perform_checkout',
    SctPermission.designateCaptain => 'designate_captain',
    SctPermission.designateHelper => 'designate_helper',
    SctPermission.manageEvent => 'manage_event',
    SctPermission.manageEventStaff => 'manage_event_staff',
  };

  static SctPermission? tryParse(String raw) {
    final code = raw.trim().toLowerCase();
    for (final p in SctPermission.values) {
      if (p.sqlCode == code) return p;
    }
    // Legado
    return switch (code) {
      'manage_passages' => SctPermission.editPassages,
      'manage_vehicles' => SctPermission.createVehicles,
      'edit_passenger_list' => SctPermission.allocatePassengers,
      'perform_checkin' => SctPermission.performCheckIn,
      'view_financial_data' => SctPermission.viewFinancialData,
      'view_receipts' => SctPermission.viewReceipts,
      'export_data' => SctPermission.exportLists,
      'manage_event' => SctPermission.manageEvent,
      'manage_event_staff' => SctPermission.manageEventStaff,
      _ => null,
    };
  }
}

/// As dez permissões operacionais configuráveis do Ajudante do Coordenador.
const coordinatorHelperOperationalPermissions = <SctPermission>[
  SctPermission.registerPassages,
  SctPermission.editPassages,
  SctPermission.deletePassages,
  SctPermission.createVehicles,
  SctPermission.allocatePassengers,
  SctPermission.exportLists,
  SctPermission.performCheckIn,
  SctPermission.performCheckOut,
  SctPermission.designateCaptain,
  SctPermission.designateHelper,
];
