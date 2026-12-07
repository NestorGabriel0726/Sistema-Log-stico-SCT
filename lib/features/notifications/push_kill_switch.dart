/// I11: client-visible mirror of the unified push kill switch.
///
/// Defaults OFF. A Flutter/client flag **cannot** arm server operations or
/// enable real HTTP / FCM. Server state remains authoritative.
class PushKillSwitch {
  const PushKillSwitch({
    this.serverArmed = false,
    this.clientWantEnabled = false,
  });

  /// Reflects the last known server/FIXTURE policy. Never inferred from headers.
  final bool serverArmed;

  /// Local preference only — ignored for arming when server is OFF.
  final bool clientWantEnabled;

  /// Effective availability for starting local push pilot flows.
  bool get allowsLocalPilotStart => serverArmed && clientWantEnabled;

  /// Real send / FCM / production attestation are never enabled from the client.
  bool get allowsRealHttp => false;
  bool get allowsProductionAttestation => false;
  bool get allowsFlutterOverride => false;

  PushKillSwitch copyWith({bool? serverArmed, bool? clientWantEnabled}) =>
      PushKillSwitch(
        serverArmed: serverArmed ?? this.serverArmed,
        clientWantEnabled: clientWantEnabled ?? this.clientWantEnabled,
      );
}

/// Compile-time default remains OFF regardless of dart-defines for send paths.
const PushKillSwitch kDefaultPushKillSwitch = PushKillSwitch();
