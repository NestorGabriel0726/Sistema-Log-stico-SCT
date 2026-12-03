import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app/app.dart';
import 'core/config/app_config.dart';
import 'data/local_app_store.dart';
import 'data/providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Prefetch da família Inter usada por AppTheme (desacoplado do ThemeData).
  try {
    await GoogleFonts.pendingFonts([GoogleFonts.inter()]);
  } catch (e, st) {
    debugPrint('SCT: Falha ao pré-carregar fonte Inter ($e).\n$st');
  }

  // Inicializa o Supabase quando auth remoto e/ou backend operacional solicitam.
  if (AppConfig.wantsSupabaseClient) {
    if (AppConfig.supabaseConfigured) {
      try {
        await Supabase.initialize(
          url: AppConfig.supabaseUrl,
          publishableKey: AppConfig.supabaseAnonKey,
        );
        AppConfig.supabaseInitialized = true;
        AppConfig.supabaseInitError = null;
        debugPrint('SCT: Supabase client inicializado com sucesso.');
      } catch (e, st) {
        debugPrint('SCT: Falha ao inicializar Supabase ($e).\n$st');
        AppConfig.supabaseInitialized = false;
        AppConfig.supabaseInitError = e.toString();
      }
    } else {
      AppConfig.supabaseInitialized = false;
      AppConfig.supabaseInitError =
          'Variáveis SUPABASE_URL e SUPABASE_ANON_KEY não fornecidas.';
    }
  } else {
    AppConfig.supabaseInitialized = false;
    AppConfig.supabaseInitError = null;
  }

  final remoteReady = AppConfig.canUseSupabase;
  // Sessão remota não carrega seed nem o JSON local para a memória.
  // O arquivo permanece no aparelho; outras telas ainda não leem o remoto.
  final store = LocalAppStore(applyOperationalSeed: !remoteReady);
  if (!AppConfig.hasBackendConfigurationError && !remoteReady) {
    await store.hydrate();
  }

  runApp(
    ProviderScope(
      overrides: [localStoreProvider.overrideWith((ref) => store)],
      child: const TransportApp(),
    ),
  );
}
