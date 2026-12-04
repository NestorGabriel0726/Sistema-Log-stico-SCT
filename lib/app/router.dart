import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/config/auth_mode.dart';
import 'operational_ui_boundary.dart';
import '../data/identity_providers.dart';
import '../data/authorization_providers.dart';
import '../data/providers.dart';
import '../features/auth/create_environment_page.dart';
import '../features/auth/environment_hub_page.dart';
import '../features/auth/environment_invites_page.dart';
import '../features/auth/forgot_password_page.dart';
import '../features/auth/global_access_panel_page.dart';
import '../features/auth/invite_landing_page.dart';
import '../features/auth/login_page.dart';
import '../features/auth/register_page.dart';
import '../features/event/event_detail_page.dart';
import '../features/events/events_page.dart';
import '../features/welcome/welcome_page.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final authMode = ref.watch(authModeProvider);

  final epoch = ref.watch(operationalUiEpochProvider);
  final refresh = _RouterRefresh(ref, authMode);
  // Preserve the explicit pending invitation across authentication; never
  // restore an operational route or draft from a previous scope.
  final pendingInvite = authMode == AuthMode.supabase
      ? ref.read(identitySessionControllerProvider).pendingInvite : null;
  final initialRemoteLocation = pendingInvite?.isValid == true
      ? Uri(path: '/invite', queryParameters: {
          'id': pendingInvite!.invitationId, 'token': pendingInvite.token,
        }).toString()
      : '/auth/environment';
  final router = GoRouter(
    navigatorKey: GlobalKey<NavigatorState>(),
    initialLocation: epoch.enforced && epoch.scope != null
        ? initialRemoteLocation
        : authMode == AuthMode.supabase ? '/auth/login' : '/',
    overridePlatformDefaultLocation: epoch.enforced && epoch.scope != null,
    redirect: (context, state) {
      final location = state.matchedLocation;
      final uri = state.uri;

      if (authMode == AuthMode.local) {
        final user = ref.read(localStoreProvider).user;
        final onWelcome = location == '/';
        if (user == null && !onWelcome) return '/';
        if (user != null && onWelcome) return '/events';
        if (location.startsWith('/auth') || location.startsWith('/invite')) {
          return '/';
        }
        return null;
      }

      final identity = ref.read(identitySessionControllerProvider);
      if (identity.session.restoring) return null;

      final account = identity.account;
      final hasEnv = identity.environment != null;
      final hasPendingInvite = identity.pendingInvite?.isValid == true;
      final onAuthFlow =
          location.startsWith('/auth/login') ||
          location.startsWith('/auth/register') ||
          location.startsWith('/auth/forgot');
      final onCreateEnv = location.startsWith('/auth/create-environment');
      final onHub = location.startsWith('/auth/environment');
      final onInvitesAdmin = location.startsWith('/auth/invites');
      final onAccessPanel = location.startsWith('/auth/access');
      final onInviteLanding = location.startsWith('/invite');
      final onWelcome = location == '/';

      // Deep link de convite sempre acessível (captura contexto).
      if (onInviteLanding) return null;

      if (account == null) {
        if (onAuthFlow) return null;
        if (hasPendingInvite) return '/auth/login';
        return '/auth/login';
      }

      if (!hasEnv) {
        if (hasPendingInvite) {
          final invite = identity.pendingInvite!;
          return '/invite?id=${invite.invitationId}&token=${invite.token}';
        }
        if (onCreateEnv) return null;
        return '/auth/create-environment';
      }

      if (epoch.enforced && !epoch.isCurrent &&
          (location.startsWith('/events') || onInvitesAdmin || onAccessPanel)) {
        return '/auth/environment';
      }
      final localUser = ref.read(localStoreProvider).user;
      if (location.startsWith('/events')) {
        if (localUser == null) return '/auth/environment';
        return null;
      }
      if (onInvitesAdmin) {
        if (epoch.enforced
            ? ref.read(authorizationContextProvider).isEnvironmentAdmin
            : identity.environment?.isAdmin == true) {
          return null;
        }
        return '/auth/environment';
      }
      if (onAccessPanel) {
        // Admin ou Coordenador (validação fina na própria tela).
        if (identity.environment != null) return null;
        return '/auth/environment';
      }
      if (onHub || onCreateEnv || onAuthFlow || onWelcome) {
        if (onHub) return null;
        return '/auth/environment';
      }

      // Query residual de invite após login
      if (uri.queryParameters['invite'] == '1' && hasPendingInvite) {
        final invite = identity.pendingInvite!;
        return '/invite?id=${invite.invitationId}&token=${invite.token}';
      }
      return null;
    },
    refreshListenable: refresh,
    routes: [
      GoRoute(path: '/', builder: (_, __) => const WelcomePage()),
      GoRoute(path: '/auth/login', builder: (_, __) => const LoginPage()),
      GoRoute(path: '/auth/register', builder: (_, __) => const RegisterPage()),
      GoRoute(
        path: '/auth/forgot',
        builder: (_, __) => const ForgotPasswordPage(),
      ),
      GoRoute(
        path: '/auth/create-environment',
        builder: (_, __) => const CreateEnvironmentPage(),
      ),
      GoRoute(
        path: '/auth/environment',
        builder: (_, __) => const EnvironmentHubPage(),
      ),
      GoRoute(
        path: '/auth/invites',
        builder: (_, __) => const EnvironmentInvitesPage(),
      ),
      GoRoute(
        path: '/auth/access',
        builder: (_, __) => const GlobalAccessPanelPage(),
      ),
      GoRoute(
        path: '/invite',
        builder: (_, state) {
          final id = state.uri.queryParameters['id'] ?? '';
          final token = state.uri.queryParameters['token'] ?? '';
          return InviteLandingPage(invitationId: id, token: token);
        },
      ),
      GoRoute(
        path: '/events',
        builder: (_, __) => const EventsPage(),
        routes: [
          GoRoute(
            path: ':id',
            builder: (_, state) {
              final id = state.pathParameters['id'] ?? '';
              return EventDetailPage(eventId: id);
            },
          ),
        ],
      ),
    ],
  );
  ref.onDispose(() {
    router.dispose();
    refresh.dispose();
  });
  return router;
});

class _RouterRefresh extends ChangeNotifier {
  _RouterRefresh(this._ref, this._authMode) {
    _ref.listen(localStoreProvider, (_, __) => notifyListeners());
    if (_authMode == AuthMode.supabase) {
      _ref.listen(
        identitySessionControllerProvider,
        (_, __) => notifyListeners(),
      );
    }
  }

  final Ref _ref;
  final AuthMode _authMode;
}
