import '../../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_mode_provider.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/repositories/events_repository.dart';
import '../../../domain/repositories/repositories_provider.dart';

/// Administrative settings remain separate from visual vehicle staff labels.
class RemoteEventSettingsTab extends ConsumerStatefulWidget {
  const RemoteEventSettingsTab({super.key,required this.eventId});
  final String eventId;
  @override
  ConsumerState<RemoteEventSettingsTab> createState()=>_RemoteEventSettingsTabState();
}
class _RemoteEventSettingsTabState extends ConsumerState<RemoteEventSettingsTab> {
  bool _busy=false;
  Future<void> _patch({bool? captain,bool? helper}) async {
    if(!OperationalUiBoundary.isCurrent(context) || _busy || !ref.read(eventEffectiveAccessProvider(widget.eventId)).canManageEvent)return;
    final repo=ref.read(eventsRepositoryProvider);
    if(repo is! RemoteEventCheckinSettings)return;
    setState(()=>_busy=true);
    try {
      final result=await (repo as RemoteEventCheckinSettings).patchCheckinSettings(
        eventId:widget.eventId,captain:captain,helper:helper);
      if((!mounted || !OperationalUiBoundary.isCurrent(context)))return;
      ref.invalidateOperationalEventDetail(widget.eventId);
      await showStoreMessage(context,result);
    }finally{if((mounted && OperationalUiBoundary.isCurrent(context)))setState(()=>_busy=false);}
  }
  @override
  Widget build(BuildContext context){
    final access=ref.watch(eventEffectiveAccessProvider(widget.eventId));
    if(!access.isReady||!access.canManageEvent)return const EmptyState(
      icon:Icons.lock_outline,title:'Configurações restritas',subtitle:'Somente a coordenação autorizada pode gerenciar o evento.');
    final data=ref.watchOperational(eventDetailProvider(widget.eventId));
    return data.when(
      loading:()=>const Center(child:CircularProgressIndicator()),
      error:(_,__)=>EmptyState(icon:Icons.cloud_off_outlined,title:'Configurações indisponíveis',
        subtitle:'Não foi possível confirmar o evento remoto.',
        action:TextButton(onPressed:()=>ref.invalidateOperationalEventDetail(widget.eventId),child:const Text('Atualizar'))),
      data:(event){
        if(event==null)return const EmptyState(icon:Icons.error_outline,title:'Evento não encontrado',subtitle:'Atualize a lista de eventos.');
        return ListView(padding:const EdgeInsets.all(AppSpacing.lg),children:[
          Card(child:Column(children:[
            const ListTile(leading:Icon(Icons.shield_outlined),title:Text('Equipe e permissões')),
            ListTile(title:const Text('Gerenciar usuários e acessos'),subtitle:const Text('Perfis, permissões individuais e escopo dos veículos.'),
              trailing:const Icon(Icons.chevron_right),onTap:()=>context.push('/auth/access')),
          ])),
          const SizedBox(height:AppSpacing.lg),
          Card(child:Column(children:[
            const ListTile(leading:Icon(Icons.how_to_reg_outlined),title:Text('Controle de Check-in da Equipe')),
            if(_busy)const LinearProgressIndicator(),
            SwitchListTile(title:const Text('Capitão pode fazer check-in'),
              value:event.captainCheckinEnabled,onChanged:_busy?null:(v)=>_patch(captain:v)),
            SwitchListTile(title:const Text('Ajudante do capitão pode fazer check-in'),
              value:event.helperCheckinEnabled,onChanged:_busy?null:(v)=>_patch(helper:v)),
          ])),
          const SizedBox(height:AppSpacing.lg),
          Card(child:Padding(padding:const EdgeInsets.all(AppSpacing.md),child:Column(
            crossAxisAlignment:CrossAxisAlignment.start,children:[
              const Text('Aparência e Tema'),
              const SizedBox(height:AppSpacing.sm),
              SegmentedButton<ThemeMode>(segments:const [
                ButtonSegment(value:ThemeMode.light,label:Text('Claro')),
                ButtonSegment(value:ThemeMode.dark,label:Text('Escuro')),
                ButtonSegment(value:ThemeMode.system,label:Text('Automático')),
              ],selected:{ref.watch(themeModeProvider)},onSelectionChanged:(v)=>ref.read(themeModeProvider.notifier).setMode(v.first)),
            ],
          ))),
        ]);
      },
    );
  }
}
