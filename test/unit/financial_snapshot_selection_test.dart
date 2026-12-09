import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/config/app_config.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';

void main() {
  test('release snapshot selection defaults off', () {
    final container = ProviderContainer(overrides: [
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      supabaseClientProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    expect(AppConfig.financialSnapshotEnabled, isFalse);
    expect(container.read(financialSnapshotEnabledProvider), isFalse);
    expect(container.read(financialSnapshotLoaderProvider), isNull);
  });

  test('release selection cannot activate remote reads in local mode', () {
    final container = ProviderContainer(overrides: [
      backendModeProvider.overrideWithValue(BackendMode.local),
      financialSnapshotEnabledProvider.overrideWithValue(true),
      supabaseClientProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    expect(container.read(financialSnapshotLoaderProvider), isNull);
  });

  test('selected remote release without SDK fails closed', () {
    final container = ProviderContainer(overrides: [
      backendModeProvider.overrideWithValue(BackendMode.supabase),
      financialSnapshotEnabledProvider.overrideWithValue(true),
      supabaseClientProvider.overrideWithValue(null),
    ]);
    addTearDown(container.dispose);
    expect(() => container.read(financialSnapshotLoaderProvider), throwsStateError);
  });
}
