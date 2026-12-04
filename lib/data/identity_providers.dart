import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/repositories/repositories_provider.dart';
import 'identity_session_controller.dart';
import 'providers.dart';

final identitySessionControllerProvider =
    ChangeNotifierProvider<IdentitySessionController>((ref) {
      final controller = IdentitySessionController(
        authRepository: ref.watch(authRepositoryProvider),
        invitationsRepository: ref.watch(invitationsRepositoryProvider),
        // Depend on the store instance, not each notification. Logout mutates
        // that store before awaiting Auth; rebuilding here disposes its caller.
        localStore: ref.watch(localStoreProvider.notifier),
      );
      // Fire-and-forget restore; UI observa `session.restoring`.
      // ChangeNotifierProvider já chama dispose() no notifier.
      controller.start();
      return controller;
    });
