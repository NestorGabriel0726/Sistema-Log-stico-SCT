import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';

void main() {
  group('mapSupabaseError — edição remota de passagem (B.2.6.4)', () {
    final cases = <String, String>{
      'EXPECTED_AMOUNT_BELOW_RECEIVED':
          'valor esperado abaixo do total já recebido',
      'DUPLICATE_PASSENGER_IN_PAYLOAD': 'mais de uma vez na edição',
      'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY':
          'alocação ou check-in registrado',
      'COLO_REQUIRES_RESPONSIBLE': 'responsável cadastrado na mesma passagem',
      'RESPONSIBLE_PASSENGER_NOT_FOUND': 'Responsável do Colo não encontrado',
      'RESPONSIBLE_CANNOT_BE_SELF': 'não pode ser o próprio passageiro',
      'RESPONSIBLE_NOT_IN_SAME_PASSAGE': 'pertencer à mesma passagem',
      'RESPONSIBLE_MUST_BE_PAYING_NON_COLO': 'passageiro pagante (não Colo)',
      'RESPONSIBLE_MISSING_COLO_DAYS': 'dias do responsável',
      'IMPLICIT_PASSENGER_REMOVAL_NOT_ALLOWED':
          'excluir passageiros por omissão',
      'CANNOT_REMOVE_COLO_RESPONSIBLE': 'responsável por um Colo',
    };

    for (final entry in cases.entries) {
      test(
        'mapeia ${entry.key} com mensagem amigável e sem expor valores financeiros',
        () {
          final raw = Exception(
            'PostgrestException(message: ${entry.key}, code: P0001, details: R\$ 999,99)',
          );
          final res = mapSupabaseError(raw);
          expect(res.ok, isFalse);
          expect(res.message, contains(entry.value));
          expect(res.message, isNot(contains('R\$')));
          expect(res.message, isNot(contains('999,99')));
          expect(res.message, isNot(contains(entry.key)));
        },
      );
    }
  });
}
