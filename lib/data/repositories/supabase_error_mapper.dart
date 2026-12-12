import '../../domain/models.dart';
import 'supabase_mappers.dart';

StoreResult mapSupabaseError(Object error) {
  if (error is RemoteSchemaIncompatibleException) {
    return StoreResult.error(
      error.message,
      errorCode: RemoteSchemaIncompatibleException.code,
    );
  }
  final text = error.toString();
  if (text.contains(RemoteSchemaIncompatibleException.code)) {
    final idx = text.indexOf(RemoteSchemaIncompatibleException.code);
    final detail = text
        .substring(idx + RemoteSchemaIncompatibleException.code.length)
        .replaceFirst(RegExp(r'^:\s*'), '')
        .trim();
    return StoreResult.error(
      detail.isEmpty
          ? 'Schema remoto incompatível com o domínio atual. '
                'Atualize o backend Supabase antes de continuar.'
          : detail,
      errorCode: RemoteSchemaIncompatibleException.code,
    );
  }
  const codes = <String, String>{
    'PERMISSION_DENIED': 'Sem permissão para esta operação.',
    'REMOTE_SCHEMA_INCOMPATIBLE':
        'Schema remoto incompatível com o domínio atual. '
        'Atualize o backend Supabase antes de continuar.',
    'VEHICLE_FULL': 'Veículo lotado neste dia.',
    'TRAVEL_GROUP_CONFIRMATION_REQUIRED': 'O grupo mudou ou está incompleto. Atualize a lista e confirme a operação coletiva.',
    'TRAVEL_GROUP_VEHICLE_MISMATCH': 'O responsável e seus Colos devem viajar no mesmo veículo.',
    'COLO_REQUIRES_RESPONSIBLE_ALLOCATION': 'Aloque primeiro o responsável neste dia e no mesmo veículo.',
    'INVALID_TRAVEL_GROUP': 'Grupo de viagem inválido ou incompleto.',
    'STOP_REQUIRED_FOR_VEHICLE': 'Selecione o ponto de embarque do veículo.',
    'INVALID_SUBSTITUTE_PASSENGER': 'Selecione um substituto cadastrado no evento.',
    'SUBSTITUTE_ALREADY_ALLOCATED': 'O substituto já possui alocação ativa neste dia.',
    'VEHICLE_EVENT_IMMUTABLE': 'Não é possível transferir o veículo para outro evento.',
    'STOP_VEHICLE_IMMUTABLE': 'Não é possível transferir a parada para outro veículo.',
    'PASSENGER_ALREADY_ALLOCATED': 'Passageiro já alocado neste dia.',
    'PASSENGER_NOT_FOUND': 'Passageiro não encontrado.',
    'PASSENGER_INACTIVE':
        'Este passageiro está cancelado ou inativo e não pode ser alterado.',
    'VEHICLE_NOT_FOUND': 'Veículo não encontrado.',
    'VEHICLE_NOT_FOUND_IN_EVENT': 'Veículo não encontrado neste evento.',
    'VEHICLE_DOES_NOT_BELONG_TO_EVENT':
        'O veículo informado não pertence a este evento.',
    'VEHICLE_INACTIVE': 'Este veículo está inativo e não aceita esta operação.',
    'OPERATIONAL_DESIGNATION_REQUIRES_PERSON':
        'A designação operacional exige selecionar uma pessoa válida.',
    'SAME_USER_CANNOT_BE_CAPTAIN_AND_HELPER':
        'A mesma pessoa não pode ser capitão e ajudante simultaneamente.',
    'PERSON_NOT_FOUND': 'Pessoa não encontrada.',
    'PERSON_DOES_NOT_BELONG_TO_CONGREGATION':
        'A pessoa selecionada não pertence à congregação deste evento.',
    'PERSON_NOT_IN_EVENT':
        'A pessoa selecionada não está cadastrada como passageiro deste evento.',
    'PERSON_INACTIVE_IN_EVENT':
        'A pessoa selecionada está inativa ou cancelada neste evento.',
    'MISSING_PERSON_ID':
        'Identificador da pessoa (people.id) ausente para a designação remota.',
    'INVALID_VEHICLE_NAME': 'Informe o nome do veículo.',
    'INVALID_STOP_NAME': 'Informe o nome de todos os pontos de parada.',
    'INVALID_STOP_SEQUENCE':
        'A sequência dos pontos de parada é inválida ou duplicada.',
    'CAPACITY_LESS_THAN_OCCUPANCY':
        'A capacidade informada não pode ser menor que a ocupação atual do veículo.',
    'OLD_STOP_DOES_NOT_BELONG_TO_VEHICLE':
        'O ponto de parada original informado para reatribuição não pertence a este veículo.',
    'NEW_STOP_DOES_NOT_BELONG_TO_VEHICLE':
        'O ponto de parada de destino informado para reatribuição não pertence a este veículo.',
    'INVALID_STOPS_PAYLOAD':
        'Os dados dos pontos de parada enviados são inválidos.',
    'INVALID_REASSIGN_PAYLOAD':
        'Os dados de reatribuição de paradas enviados são inválidos.',
    'VEHICLE_PHYSICAL_DELETE_FORBIDDEN':
        'A exclusão física de veículos não é permitida.',
    'VEHICLE_STOP_DELETE_FORBIDDEN':
        'A exclusão direta de pontos de parada não é permitida.',
    'ALLOCATION_NOT_FOUND_OR_INACTIVE': 'Alocação não encontrada ou inativa.',
    'ALLOCATION_EVENT_MISMATCH':
        'A alocação não corresponde ao evento ou ao veículo informado.',
    'CANNOT_RELOCATE_TO_SAME_VEHICLE': 'O passageiro já está neste veículo.',
    'CHECKIN_NOT_ALLOWED_INACTIVE_ALLOCATION':
        'Check-in permitido apenas para alocações ativas.',
    'CHECKIN_NOT_ALLOWED': 'Check-in não autorizado para o seu perfil.',
    'CHECKIN_DISABLED_FOR_CAPTAIN':
        'Check-in de capitão desativado pelo coordenador.',
    'CHECKIN_DISABLED_FOR_HELPER':
        'Check-in de ajudante desativado pelo coordenador.',
    'CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE':
        'Você só pode realizar check-in no seu veículo atribuído.',
    'HELPER_NOT_ASSIGNED_TO_THIS_VEHICLE':
        'Você só pode realizar check-in no seu veículo atribuído.',
    'PASSAGE_NOT_FOUND': 'Passagem não encontrada.',
    'PASSAGE_NOT_ACTIVE':
        'Esta passagem não está ativa e não aceita alterações.',
    'PASSENGER_NAME_REQUIRED': 'Informe o nome do passageiro.',
    'INVALID_DOCUMENT_TYPE':
        'Tipo de documento inválido. Selecione RG, CPF, Certidão ou Outro.',
    'PASSENGER_DAYS_REQUIRED':
        'Selecione ao menos um dia de viagem para o passageiro.',
    'DAY_IDS_EMPTY': 'Selecione ao menos um dia de viagem para o passageiro.',
    'INVALID_EVENT_DAYS':
        'Um ou mais dias informados não pertencem a este evento.',
    'PASSENGER_ALREADY_IN_PASSAGE':
        'Este passageiro já está cadastrado nesta passagem.',
    'PASSENGER_ALREADY_IN_EVENT':
        'Este passageiro já está cadastrado neste evento.',
    'INVALID_AMOUNT': 'Valor inválido.',
    'INVALID_PAYMENT_AMOUNT': 'Informe um valor de pagamento válido.',
    'PAYMENT_METADATA_WITHOUT_PAYMENT': 'Dados de pagamento exigem um recebimento.',
    'INVALID_PAYER_NAME': 'Informe quem pagou.',
    'PAYER_CONGREGATION_MISMATCH': 'O pagador não pertence a este ambiente.',
    'PAYMENT_ALLOCATION_EXCEEDS_PAYMENT_AMOUNT': 'As destinações ultrapassam o valor recebido.',
    'PASSENGER_DAY_ALLOCATION_EXCEEDS_DAILY_FARE': 'A destinação ultrapassa o saldo do passageiro neste dia.',
    'FINANCIAL_COVERAGE_PENDING': 'O pagamento deste passageiro/dia ainda não está quitado.',
    'FINANCIAL_COVERAGE_AMBIGUOUS': 'Não foi possível confirmar a quitação individual. Revise as destinações.',
    'ALLOCATION_FINANCIAL_CONTEXT_INVALID': 'Não foi possível validar a passagem e o dia.',
    'ACTIVE_VEHICLE_ALLOCATION_LOSES_FINANCIAL_COVERAGE': 'A alteração deixaria um passageiro já alocado sem cobertura financeira.',
    'R53_INVALID_COLO_CONTEXT': 'A data de nascimento do Colo deve ser compatível com o início do evento.',
    'ACTIVE_ALLOCATION_SEAT_CATEGORY_CHANGE': 'Retire a alocação antes de alterar a ocupação de vaga.',
    'PAYMENT_ALREADY_VOIDED': 'Este pagamento já foi estornado.',
    'VOIDED_PAYMENT_CANNOT_RECEIVE_ALLOCATIONS': 'Pagamentos estornados não podem receber destinações.',
    'CANNOT_REMOVE_EXISTING_PAYMENT_ALLOCATION': 'Não é possível remover integralmente uma destinação existente.',
    'PASSENGER_HAS_FINANCIAL_HISTORY': 'O passageiro possui histórico financeiro protegido.',
    'PASSENGER_DAY_HAS_FINANCIAL_HISTORY': 'O dia possui histórico financeiro protegido.',
    'STOP_NOT_IN_VEHICLE': 'O ponto de parada não pertence a este veículo.',
    'STOP_NOT_FOUND_FOR_VEHICLE':
        'O ponto de parada não pertence a este veículo.',
    'STOP_REQUIRED': 'Selecione um ponto de parada válido.',
    'STOP_HAS_PASSENGERS':
        'Este ponto possui passageiros vinculados. Reatribua-os antes de excluir.',
    'DAYS_HAVE_PASSENGERS_CANNOT_SHRINK_PERIOD':
        'Não é possível reduzir o período: existem passageiros vinculados aos dias removidos.',
    'DEADLINE_PASSED': 'O prazo para inclusão de passagens já expirou.',
    'COORDINATOR_MEMBERSHIP_REQUIRED':
        'É necessário ter perfil de coordenador ativo na congregação.',
    'MULTIPLE_CONGREGATIONS_SPECIFY_ONE':
        'Mais de um ambiente ativo encontrado. Não foi possível identificar o ambiente do evento.',
    'EVENT_NOT_FOUND': 'Evento não encontrado.',
    'EVENT_PHYSICAL_DELETE_FORBIDDEN':
        'A exclusão física de eventos não é permitida. Utilize o arquivamento para preservar o histórico.',
    'CHECKIN_NOT_FOUND': 'Check-in não encontrado.',
    'INVALID_EVENT_DATES': 'Data de término não pode ser anterior ao início.',
    'INVALID_CAPACITY': 'Capacidade física ou local inválida.',
    'ENVIRONMENT_ALREADY_ASSOCIATED':
        'Esta conta já está associada a um ambiente SCT. '
        'Não é possível criar outro ambiente nesta etapa.',
    'INVALID_ENVIRONMENT_NAME': 'Informe o nome do ambiente SCT.',
    'INVALID_ENVIRONMENT_CITY': 'Informe a cidade.',
    'INVALID_ENVIRONMENT_STATE': 'Informe o estado (UF).',
    'INVALID_INVITATION_TOKEN': 'Convite inválido.',
    'INVITATION_EXPIRED': 'Este convite expirou.',
    'INVITATION_REVOKED': 'Este convite foi revogado.',
    'INVITATION_ALREADY_ACCEPTED': 'Este convite já foi utilizado.',
    'INVITATION_NOT_PENDING': 'Este convite não está mais pendente.',
    'EMAIL_MISMATCH':
        'Esta conta não corresponde ao convite. Entre com o e-mail convidado.',
    'INVITATION_KIND_UNSUPPORTED': 'Tipo de convite não suportado.',
    'INVALID_PERMISSION_KEY':
        'Chave de permissão desconhecida ou não permitida.',
    'VIEW_FINANCIAL_NOT_CONFIGURABLE':
        'A leitura financeira obrigatória não pode ser desativada.',
    'DEPRECATED_CATEGORY_EXEMPT':
        'A categoria legada EXEMPT está depreciada. Utilize COLO com data de nascimento e documento.',
    'COLO_REQUIRES_BIRTH_DATE': 'Colo exige data de nascimento.',
    'COLO_REQUIRES_DOCUMENT': 'Colo exige tipo e número de documento.',
    'COLO_REQUIRES_RESPONSIBLE':
        'Colo exige um responsável cadastrado na mesma passagem.',
    'RESPONSIBLE_PASSENGER_NOT_FOUND': 'Responsável do Colo não encontrado.',
    'RESPONSIBLE_CANNOT_BE_SELF':
        'O responsável do Colo não pode ser o próprio passageiro.',
    'COLO_CANNOT_BE_SELF_RESPONSIBLE':
        'O responsável do Colo não pode ser o próprio passageiro.',
    'RESPONSIBLE_NOT_IN_SAME_PASSAGE':
        'O responsável do Colo deve pertencer à mesma passagem.',
    'RESPONSIBLE_MUST_BE_PAYING_NON_COLO':
        'O responsável do Colo deve ser um passageiro pagante (não Colo).',
    'RESPONSIBLE_MISSING_COLO_DAYS':
        'Todos os dias de transporte do Colo devem estar nos dias do responsável.',
    'PASSAGE_CANNOT_BE_EMPTY':
        'A passagem precisa manter ao menos um passageiro.',
    'CANNOT_REMOVE_LAST_PASSENGER':
        'Não é possível remover o último passageiro da passagem.',
    'PASSENGERS_REQUIRED': 'Informe ao menos um passageiro.',
    'PASSENGER_DOES_NOT_BELONG_TO_PASSAGE':
        'O passageiro informado não pertence a esta passagem.',
    'DUPLICATE_PASSENGER_IN_PAYLOAD':
        'O mesmo passageiro foi informado mais de uma vez na edição. Recarregue a passagem e tente novamente.',
    'EXPECTED_AMOUNT_BELOW_RECEIVED':
        'Não é possível salvar: a edição reduziria o valor esperado abaixo do total já recebido. Ajuste os dias ou a categoria dos passageiros.',
    'PASSENGER_HAS_OPERATIONAL_HISTORY_ON_REMOVED_DAY':
        'Não é possível remover um dia em que o passageiro já possui alocação ou check-in registrado.',
    'DAY_DOES_NOT_BELONG_TO_EVENT':
        'Um ou mais dias informados não pertencem a este evento.',
    'CANNOT_REMOVE_COLO_RESPONSIBLE':
        'Não é possível remover este passageiro: ele é responsável por um Colo.',
    'CANNOT_REMOVE_VEHICLE_STAFF_PASSENGER':
        'Não é possível remover um passageiro designado como capitão ou ajudante de veículo.',
    'REMOVED_PASSENGER_HAS_OPERATIONAL_RECORDS':
        'Não é possível remover um passageiro com alocações ou check-ins registrados.',
    'CANNOT_REMOVE_PASSENGER_WITH_SHARED_OR_UNALLOCATED_PAYMENTS':
        'Não é possível remover o passageiro: há pagamentos vinculados à passagem.',
    'PASSAGE_HAS_PAYMENTS':
        'Esta passagem possui registros financeiros e não pode ser excluída.',
    'PASSAGE_HAS_OPERATIONAL_RECORDS':
        'Esta passagem possui registros operacionais vinculados e não pode ser excluída.',
    'PASSAGE_PASSENGER_SHARED_WITH_OTHER_PASSAGE':
        'Há passageiros vinculados a outra passagem. A exclusão não pode ser realizada.',
    'IMPLICIT_PASSENGER_REMOVAL_NOT_ALLOWED':
        'A atualização não pode excluir passageiros por omissão. Utilize uma operação de remoção segura.',
    'INVALID_CHECKIN_OUTCOME': 'Desfecho de check-in inválido.',
    'EARLY_CHECKIN_BLOCKED':
        'Check-in antecipado bloqueado. Confirme explicitamente como coordenador.',
    'EARLY_CHECKIN_REQUIRES_COORDINATOR':
        'Check-in antecipado exige perfil de coordenador.',
    'EVENT_NOT_ACCEPTING_OPERATIONS':
        'Este evento está encerrado ou arquivado e não aceita alterações.',
  };
  for (final entry in codes.entries) {
    if (RegExp('\\b${entry.key}\\b').hasMatch(text)) {
      return StoreResult.error(entry.value, errorCode: entry.key);
    }
  }
  return const StoreResult.error('Falha de comunicação com o servidor.');
}
