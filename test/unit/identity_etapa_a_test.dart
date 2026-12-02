import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/app_config.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/identity_session_controller.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/local_invitations_repository.dart';
import 'package:transport_logistics/data/repositories/memory_auth_repository.dart';
import 'package:transport_logistics/domain/identity_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/local_auth_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Etapa A — MemoryAuthRepository', () {
    late MemoryAuthRepository auth;

    setUp(() {
      auth = MemoryAuthRepository();
    });

    test('cadastro com nome, e-mail e senha', () async {
      final result = await auth.signUp(
        fullName: 'Ana Silva',
        email: 'ana@example.com',
        password: 'secret12',
      );
      expect(result.ok, isTrue);
      expect(auth.currentAccount?.fullName, 'Ana Silva');
      expect(auth.currentAccount?.email, 'ana@example.com');
    });

    test('cadastro não cria ambiente automaticamente', () async {
      await auth.signUp(
        fullName: 'Ana Silva',
        email: 'ana@example.com',
        password: 'secret12',
      );
      final envs = await auth.listMyEnvironments();
      expect(envs, isEmpty);
      expect(auth.currentEnvironment, isNull);
    });

    test('login por e-mail e senha', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      await auth.signOut();
      expect(auth.currentAccount, isNull);

      final login = await auth.signInWithPassword(
        email: 'ana@example.com',
        password: 'secret12',
      );
      expect(login.ok, isTrue);
      expect(auth.currentAccount?.email, 'ana@example.com');
    });

    test('credenciais inválidas', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      await auth.signOut();
      final bad = await auth.signInWithPassword(
        email: 'ana@example.com',
        password: 'wrong',
      );
      expect(bad.ok, isFalse);
      expect(bad.message, contains('inválidos'));
    });

    test('logout limpa sessão', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      await auth.signOut();
      expect(auth.currentAccount, isNull);
      expect(auth.currentEnvironment, isNull);
    });

    test('criação explícita de ambiente atribui ADMIN ao criador', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      final created = await auth.createEnvironment(
        name: 'Ambiente Norte',
        city: 'Salvador',
        state: 'BA',
      );
      expect(created.ok, isTrue);
      expect(auth.currentEnvironment?.role, EnvironmentRole.admin);
      expect(auth.currentEnvironment?.isAdmin, isTrue);
      expect(auth.currentEnvironment?.name, 'Ambiente Norte');
    });

    test('não permite criar segundo ambiente se já associado', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      expect(
        (await auth.createEnvironment(
          name: 'A1',
          city: 'Salvador',
          state: 'BA',
        )).ok,
        isTrue,
      );
      final second = await auth.createEnvironment(
        name: 'A2',
        city: 'Salvador',
        state: 'BA',
      );
      expect(second.ok, isFalse);
      expect(second.message, contains('já está associada'));
    });

    test('cliente não atribui ADMIN a outro usuário por parâmetro', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      final forced = await auth.createEnvironmentForcingAdminUserId(
        'outro-user-id',
      );
      expect(forced.ok, isFalse);
      expect(forced.message, contains('sessão autenticada'));
    });

    test('recuperação de sessão mantém conta e ambiente', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      await auth.createEnvironment(
        name: 'Ambiente Norte',
        city: 'Salvador',
        state: 'BA',
      );
      final restored = await auth.restoreSession();
      expect(restored.account?.email, 'ana@example.com');
      expect(restored.selectedEnvironment?.role, EnvironmentRole.admin);
    });

    test('recuperação de ambiente já existente no login', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      await auth.createEnvironment(
        name: 'Ambiente Norte',
        city: 'Salvador',
        state: 'BA',
      );
      await auth.signOut();
      await auth.signInWithPassword(
        email: 'ana@example.com',
        password: 'secret12',
      );
      expect(auth.currentEnvironment?.name, 'Ambiente Norte');
      expect(auth.currentEnvironment?.role, EnvironmentRole.admin);
    });

    test('criação concorrente inconsistente é serializada pelo lock', () async {
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      final futures = List.generate(
        2,
        (_) => auth.createEnvironment(
          name: 'Ambiente Norte',
          city: 'Salvador',
          state: 'BA',
        ),
      );
      final results = await Future.wait(futures);
      final oks = results.where((r) => r.ok).length;
      final fails = results.where((r) => !r.ok).length;
      expect(oks, 1);
      expect(fails, 1);
      expect(await auth.listMyEnvironments(), hasLength(1));
    });
  });

  group('Etapa A — IdentitySessionController + LocalAppStore', () {
    test('enterLocalOperations não altera backend operacional remoto', () async {
      final auth = MemoryAuthRepository();
      final store = LocalAppStore();
      final controller = IdentitySessionController(
        authRepository: auth,
        invitationsRepository: const LocalInvitationsRepository(),
        localStore: store,
      );
      await auth.signUp(
        fullName: 'Ana',
        email: 'ana@example.com',
        password: 'secret12',
      );
      await auth.createEnvironment(
        name: 'Ambiente Norte',
        city: 'Salvador',
        state: 'BA',
      );
      await controller.start();

      final entered = controller.enterLocalOperations();
      expect(entered.ok, isTrue);
      expect(store.user?.name, 'Ana');
      expect(store.user?.role, UserRole.coordinator);
      // Backend operacional continua conceitualmente local (AppConfig default).
      expect(AppConfig.wantsSupabase, isFalse);
      expect(AppConfig.canUseSupabase, isFalse);
    });
  });

  group('Etapa A — modo local/demo preservado', () {
    test('LocalAuthRepository continua com signInLocal', () async {
      final store = LocalAppStore();
      final local = LocalAuthRepository(store);
      final result = await local.signInLocal(
        name: 'Carlos',
        role: UserRole.coordinator,
      );
      expect(result.ok, isTrue);
      expect(store.user?.name, 'Carlos');
      expect(store.user?.role, UserRole.coordinator);
    });

    test(
      'LocalAuthRepository não cria ambiente nem aceita password remoto',
      () async {
        final store = LocalAppStore();
        final local = LocalAuthRepository(store);
        final signUp = await local.signUp(
          fullName: 'Ana',
          email: 'ana@example.com',
          password: 'secret12',
        );
        expect(signUp.ok, isFalse);
        final env = await local.createEnvironment(
          name: 'X',
          city: 'Y',
          state: 'BA',
        );
        expect(env.ok, isFalse);
        expect(await local.listMyEnvironments(), isEmpty);
      },
    );
  });

  group('Etapa A — AuthMode vs BackendMode', () {
    test('enums e defaults de configuração permanecem independentes', () {
      expect(AuthMode.values.contains(AuthMode.local), isTrue);
      expect(AuthMode.values.contains(AuthMode.supabase), isTrue);
      expect(BackendMode.values.contains(BackendMode.local), isTrue);
      expect(BackendMode.values.contains(BackendMode.supabase), isTrue);
      // Sem dart-defines, ambos ficam local / não usam supabase operacional.
      expect(AppConfig.requestedBackend.toLowerCase(), 'local');
      expect(AppConfig.requestedAuth.toLowerCase(), 'local');
      expect(AppConfig.wantsSupabase, isFalse);
      expect(AppConfig.wantsSupabaseAuth, isFalse);
      expect(AppConfig.canUseSupabase, isFalse);
      expect(AppConfig.canUseSupabaseAuth, isFalse);
    });
  });
}
