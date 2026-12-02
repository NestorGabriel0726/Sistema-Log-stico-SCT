import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_config.dart';

/// Authentication provider. Independent from [BackendMode] (operational data).
enum AuthMode { local, supabase }

/// Active auth mode. Remains `local` unless `SCT_AUTH_MODE=supabase` and the
/// Supabase client initialized successfully.
final authModeProvider = Provider<AuthMode>((ref) {
  return AppConfig.canUseSupabaseAuth ? AuthMode.supabase : AuthMode.local;
});
