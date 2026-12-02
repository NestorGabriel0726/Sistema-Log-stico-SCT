import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/app_config.dart';
import 'package:transport_logistics/data/identity_session_controller.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/local_invitations_repository.dart';
import 'package:transport_logistics/data/repositories/memory_auth_repository.dart';
import 'package:transport_logistics/data/repositories/memory_invitations_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_invitations_repository.dart';
import 'package:transport_logistics/domain/identity_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/local_auth_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<
    ({
      MemoryAuthRepository auth,
      MemoryInvitationsRepository invites,
      String envId,
    })
  >
  bootstrapAdmin() async {
    final auth = MemoryAuthRepository();
    await auth.signUp(
      fullName: 'Admin',
      email: 'admin@example.com',
      password: 'secret12',
    );
    final created = await auth.createEnvironment(
      name: 'Ambiente Norte',
      city: 'Salvador',
      state: 'BA',
    );
    expect(created.ok, isTrue);
    final invites = MemoryInvitationsRepository(auth);
    return (
      auth: auth,
      invites: invites,
      envId: auth.currentEnvironment!.environmentId,
    );
  }

  group('Etapa B — criação', () {
    test('1 Administrador pode criar convite', () async {
      final ready = await bootstrapAdmin();
      final result = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      expect(result.ok, isTrue);
      final parsed = parseInvitationCreatePayload(result.message);
      expect(parsed, isNotNull);
      expect(parsed!.token.length, greaterThanOrEqualTo(64));
    });

    test('2 Usuário não administrador não pode criar convite', () async {
      final auth = MemoryAuthRepository();
      await auth.signUp(
        fullName: 'Membro',
        email: 'membro@example.com',
        password: 'secret12',
      );
      await auth.joinEnvironmentAsMember(
        environmentId: 'env-x',
        name: 'Ambiente',
        city: 'Salvador',
        state: 'BA',
      );
      expect(auth.currentEnvironment!.isAdmin, isFalse);
      final invites = MemoryInvitationsRepository(auth);
      final result = await invites.createEnvironmentInvitation(
        environmentId: 'env-x',
        email: 'outro@example.com',
      );
      expect(result.ok, isFalse);
      expect(result.message.toLowerCase(), contains('administrador'));
    });

    test('3 link tem token; armazenamento é hash', () async {
      final ready = await bootstrapAdmin();
      final result = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(result.message)!;
      final hash = ready.invites.debugTokenHashFor(parsed.invitationId);
      expect(hash, isNotNull);
      expect(hash == parsed.token, isFalse);
      expect(hash, MemoryInvitationsRepository.hashToken(parsed.token));
    });

    test('4 convite associado ao ambiente correto', () async {
      final ready = await bootstrapAdmin();
      final result = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(result.message)!;
      final list = await ready.invites.listEnvironmentInvitations(ready.envId);
      expect(list.single.environmentId, ready.envId);
      expect(list.single.id, parsed.invitationId);
    });
  });

  group('Etapa B — aceitação e restrições', () {
    test('5 e-mail correspondente aceita como MEMBER', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;

      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      // signUp autentica o convidado
      final accepted = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(accepted.ok, isTrue);
      expect(ready.auth.currentEnvironment?.environmentId, ready.envId);
      expect(ready.auth.currentEnvironment?.role, EnvironmentRole.member);
      expect(ready.auth.currentEnvironment?.isAdmin, isFalse);
      expect(ready.invites.debugCreatedEventStaff, isFalse);
    });

    test('6 e-mail diferente não aceita', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Outro',
        email: 'outro@example.com',
        password: 'secret12',
      );
      final accepted = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(accepted.ok, isFalse);
      expect(accepted.message.toLowerCase(), contains('corresponde'));
    });

    test('7 conta existente aceita após login', () async {
      final ready = await bootstrapAdmin();
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      await ready.auth.signOut();

      await ready.auth.signInWithPassword(
        email: 'admin@example.com',
        password: 'secret12',
      );
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;

      await ready.auth.signInWithPassword(
        email: 'convidado@example.com',
        password: 'secret12',
      );
      final accepted = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(accepted.ok, isTrue);
      expect(ready.auth.currentEnvironment?.role, EnvironmentRole.member);
    });

    test('8 conta nova aceita após cadastro', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'novo@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Novo',
        email: 'novo@example.com',
        password: 'secret12',
      );
      final accepted = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(accepted.ok, isTrue);
      expect(ready.auth.currentEnvironment?.role, EnvironmentRole.member);
    });

    test('9 convite expirado é recusado', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
        expiresInDays: 1,
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      ready.invites.debugExpire(parsed.invitationId);
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      final accepted = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(accepted.ok, isFalse);
      expect(accepted.message.toLowerCase(), contains('expirou'));
    });

    test('10 convite revogado é recusado', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      final revoked = await ready.invites.revokeEnvironmentInvitation(
        parsed.invitationId,
      );
      expect(revoked.ok, isTrue);
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      final accepted = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(accepted.ok, isFalse);
      expect(accepted.message.toLowerCase(), contains('revogado'));
    });

    test('11 convite aceito não pode ser reutilizado', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      expect(
        (await ready.invites.acceptEnvironmentInvitation(
          invitationId: parsed.invitationId,
          token: parsed.token,
        )).ok,
        isTrue,
      );
      final second = await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(second.ok, isFalse);
    });

    test('12 aceitações concorrentes: apenas uma sucede', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      final results = await Future.wait([
        ready.invites.acceptEnvironmentInvitation(
          invitationId: parsed.invitationId,
          token: parsed.token,
        ),
        ready.invites.acceptEnvironmentInvitation(
          invitationId: parsed.invitationId,
          token: parsed.token,
        ),
      ]);
      expect(results.where((r) => r.ok).length, 1);
      expect(results.where((r) => !r.ok).length, 1);
    });

    test(
      '13–16 aceite cria MEMBER sem ADMIN/Coordenador/ops/designações',
      () async {
        final ready = await bootstrapAdmin();
        final created = await ready.invites.createEnvironmentInvitation(
          environmentId: ready.envId,
          email: 'convidado@example.com',
        );
        final parsed = parseInvitationCreatePayload(created.message)!;
        await ready.auth.signUp(
          fullName: 'Convidado',
          email: 'convidado@example.com',
          password: 'secret12',
        );
        await ready.invites.acceptEnvironmentInvitation(
          invitationId: parsed.invitationId,
          token: parsed.token,
        );
        final env = ready.auth.currentEnvironment!;
        expect(env.role, EnvironmentRole.member);
        expect(env.isAdmin, isFalse);
        expect(env.role, isNot(EnvironmentRole.coordinator));
        expect(ready.invites.debugCreatedEventStaff, isFalse);
        expect((await ready.auth.trySelfPromoteToAdmin()).ok, isFalse);
      },
    );

    test('17 convite não acessa outro ambiente', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(ready.auth.currentEnvironment?.environmentId, ready.envId);
      expect(
        ready.auth.currentEnvironment?.environmentId,
        isNot('outro-ambiente'),
      );
    });

    test('18 escopo por evento permanece metadado (sem event_staff)', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
        eventId: 'event-future-scope',
      );
      expect(created.ok, isTrue);
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect(
        () => ready.invites.listEnvironmentInvitations(ready.envId),
        throwsA(isA<StateError>()),
      );
      await ready.auth.signInWithPassword(
        email: 'admin@example.com',
        password: 'secret12',
      );
      final listedAsAdmin = await ready.invites.listEnvironmentInvitations(
        ready.envId,
      );
      expect(listedAsAdmin.single.eventId, 'event-future-scope');
      expect(ready.invites.debugCreatedEventStaff, isFalse);
    });

    test('19 cliente não amplia permissões pelo payload', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      await ready.invites.acceptEnvironmentInvitation(
        invitationId: parsed.invitationId,
        token: parsed.token,
      );
      expect((await ready.auth.trySelfPromoteToAdmin()).ok, isFalse);
      expect(ready.auth.currentEnvironment?.role, EnvironmentRole.member);
    });
  });

  group('Etapa B — modo local e regressão Etapa A', () {
    test('20 modo local/demo continua funcionando', () async {
      final store = LocalAppStore();
      final local = LocalAuthRepository(store);
      final result = await local.signInLocal(
        name: 'Carlos',
        role: UserRole.coordinator,
      );
      expect(result.ok, isTrue);
      expect(store.user?.name, 'Carlos');
      final invites = const LocalInvitationsRepository();
      final create = await invites.createEnvironmentInvitation(
        environmentId: 'x',
        email: 'a@b.com',
      );
      expect(create.ok, isFalse);
      expect(AppConfig.wantsSupabaseAuth, isFalse);
    });

    test('IdentitySessionController preserva convite e aceita', () async {
      final ready = await bootstrapAdmin();
      final created = await ready.invites.createEnvironmentInvitation(
        environmentId: ready.envId,
        email: 'convidado@example.com',
      );
      final parsed = parseInvitationCreatePayload(created.message)!;
      await ready.auth.signUp(
        fullName: 'Convidado',
        email: 'convidado@example.com',
        password: 'secret12',
      );
      final store = LocalAppStore();
      final controller = IdentitySessionController(
        authRepository: ready.auth,
        invitationsRepository: ready.invites,
        localStore: store,
      );
      await controller.start();
      await controller.setPendingInvite(
        PendingInviteContext(
          invitationId: parsed.invitationId,
          token: parsed.token,
        ),
      );
      final accepted = await controller.acceptPendingInvite();
      expect(accepted.ok, isTrue);
      expect(controller.environment?.role, EnvironmentRole.member);
      expect(controller.pendingInvite, isNull);
    });
  });
}
