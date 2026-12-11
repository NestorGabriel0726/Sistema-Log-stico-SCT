/// Compile-time Beta scope: in-app notifications only; Push suspended.
///
/// On `sct/beta-inapp-only` this is true. Do not use to arm server Push.
class BetaInAppOnly {
  const BetaInAppOnly._();

  static const bool pushSuspended = true;
}
