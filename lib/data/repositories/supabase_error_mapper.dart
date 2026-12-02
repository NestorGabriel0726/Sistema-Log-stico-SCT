import '../../domain/models.dart';
import 'supabase_mappers.dart';

StoreResult mapSupabaseError(Object error) {
  if (error is RemoteSchemaIncompatibleException) {
    return StoreResult.error(error.message);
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
    );
  }
  const codes = <String, String>{
    'PERMISSION_DENIED': 'Sem permissão para esta operação.',
    'REMOTE_SCHEMA_INCOMPATIBLE':
        'Schema remoto incompatível com o domínio atual. '
        'Atualize o backend Supabase antes de continuar.',
    'VEHICLE_FULL': 'Veículo lotado neste dia.',
    'PASSENGER_ALREADY_ALLOCATED': 'Passageiro já alocado neste dia.',
    'PASSENGER_NOT_FOUND': 'Passageiro não encontrado.',
    'VEHICLE_NOT_FOUND': 'Veículo não encontrado.',
    'ALLOCATION_NOT_FOUND_OR_INACTIVE': 'Alocação não encontrada ou inativa.',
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
    'INVALID_AMOUNT': 'Valor inválido.',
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
    'EVENT_NOT_FOUND': 'Evento não encontrado.',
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
    'INVALID_CHECKIN_OUTCOME': 'Desfecho de check-in inválido.',
    'EARLY_CHECKIN_BLOCKED':
        'Check-in antecipado bloqueado. Confirme explicitamente como coordenador.',
    'EARLY_CHECKIN_REQUIRES_COORDINATOR':
        'Check-in antecipado exige perfil de coordenador.',
    'EVENT_NOT_ACCEPTING_OPERATIONS':
        'Este evento está encerrado ou arquivado e não aceita alterações.',
  };
  for (final entry in codes.entries) {
    if (text.contains(entry.key)) {
      return StoreResult.error(entry.value);
    }
  }
  return StoreResult.error('Falha de comunicação com o servidor.');
}
