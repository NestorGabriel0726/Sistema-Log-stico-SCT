import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/backend_mode.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/allocations_repository.dart';
import '../../../domain/repositories/repositories_provider.dart';

// Prevent overlapping dialogs and writes for the same event in this client.
// The database is authoritative across all clients.
final _busyEvents = Provider<Set<String>>((ref) => <String>{});

class _Snapshot {
  const _Snapshot(this.passengers, this.vehicles, this.allocations);
  final List<Passenger> passengers;
  final List<Vehicle> vehicles;
  final List<Allocation> allocations;

  Passenger? passenger(String id) => passengers.where((p) => p.id == id).firstOrNull;
  Vehicle? vehicle(String id) => vehicles.where((v) => v.id == id).firstOrNull;
  Allocation? current(String id) => allocations.where((a) => a.id == id && a.isActive).firstOrNull;

  List<Passenger> free(String day, String vehicleId) {
    final active = allocations.where((a) => a.isActive && a.dayId == day).toList();
    final allocated = active.map((a) => a.passengerId).toSet();
    return passengers.where((p) => p.dayIds.contains(day) && !allocated.contains(p.id) &&
        (p.category != PassengerCategory.colo ||
          active.any((a) => a.passengerId == p.responsiblePassengerId && a.vehicleId == vehicleId))).toList()
      ..sort((a,b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  // One complete responsible/COLO group for one day. Null means the
  // snapshot cannot safely represent the group; never split it locally.
  List<Allocation>? group(Allocation anchor) {
    final p = passenger(anchor.passengerId);
    if (p == null) return null;
    final rid = p.category == PassengerCategory.colo ? p.responsiblePassengerId : p.id;
    final responsible = rid == null ? null : passenger(rid);
    if (responsible == null || responsible.category == PassengerCategory.colo ||
        responsible.passageId != p.passageId) return null;
    final active = allocations.where((a) => a.isActive && a.dayId == anchor.dayId).toList();
    final guardian = active.where((a) => a.passengerId == rid).firstOrNull;
    if (guardian == null || guardian.vehicleId != anchor.vehicleId) return null;
    final result = <Allocation>[guardian];
    for (final a in active) {
      final member = passenger(a.passengerId);
      if (member == null) return null;
      if (member.category == PassengerCategory.colo && member.responsiblePassengerId == rid) {
        if (a.vehicleId != anchor.vehicleId || member.passageId != p.passageId) return null;
        result.add(a);
      }
    }
    return result.any((a) => a.id == anchor.id) ? result : null;
  }

  String names(List<Allocation> group) =>
      group.map((a) => passenger(a.passengerId)?.name ?? 'Passageiro').join(', ');
}

_Snapshot? _snapshot(WidgetRef ref, String eventId) {
  final p = ref.read(eventPassengersProvider(eventId));
  final v = ref.read(eventVehiclesProvider(eventId));
  final a = ref.read(eventAllocationsProvider(eventId));
  if (p.isLoading || v.isLoading || a.isLoading || p.hasError || v.hasError || a.hasError ||
      !p.hasValue || !v.hasValue || !a.hasValue) return null;
  if (p.requireValue.any((p) => p.eventId != eventId) ||
      v.requireValue.any((v) => v.eventId != eventId)) return null;
  return _Snapshot(p.requireValue, v.requireValue, a.requireValue);
}

bool _authorized(WidgetRef ref, String eventId, {String? desistVehicle}) {
  if (ref.read(backendModeProvider) != BackendMode.supabase) return false;
  final access = ref.read(eventEffectiveAccessProvider(eventId));
  return access.isReady && (desistVehicle == null ? access.canAllocatePassengers :
      access.canMarkPassengerDesisted(desistVehicle));
}

Future<void> _withGuard(BuildContext context, WidgetRef ref, String eventId,
    Future<void> Function() action) async {
  final busy = ref.read(_busyEvents);
  if (!busy.add(eventId)) return;
  try {
    await action();
  } catch (_) {
    if (context.mounted) {
      ref.invalidate(eventAllocationsProvider(eventId));
      await showStoreMessage(context, const StoreResult.error(
        'Operação não confirmada. Confira a lista atualizada antes de tentar novamente.'));
    }
  } finally {
    busy.remove(eventId);
  }
}

Future<void> _refreshResult(BuildContext context, WidgetRef ref, String eventId, StoreResult result) async {
  if (!context.mounted) return;
  await showStoreMessage(context, result);
  if (!context.mounted) return;
  // Refresh even after uncertain mutation responses; do not retry.
  ref.invalidate(eventAllocationsProvider(eventId));
}

Future<void> _unavailable(BuildContext context) =>
    showStoreMessage(context, const StoreResult.error('Dados operacionais incompletos. Atualize a lista.'));

Future<Passenger?> _pickPassenger(BuildContext context, List<Passenger> options, String title, {Map<String,String> details = const {}}) =>
    showModalBottomSheet<Passenger>(context: context, builder: (ctx) => ListView(
      children: [
        ListTile(title: Text(title)),
        if (options.isEmpty) const ListTile(title: Text('Nenhum passageiro disponível neste dia.')),
        for (final p in options) ListTile(title: Text(p.name), subtitle: Text(details[p.id] ?? p.category.label),
          onTap: () => Navigator.pop(ctx, p)),
      ],
    ));

Future<VehicleStop?> _pickStop(BuildContext context, Vehicle vehicle) =>
    showModalBottomSheet<VehicleStop>(context: context, builder: (ctx) => ListView(
      children: [
        const ListTile(title: Text('Selecione o ponto de embarque')),
        for (final s in vehicle.stops) ListTile(title: Text(s.name),
          subtitle: s.reference == null ? null : Text(s.reference!),
          onTap: () => Navigator.pop(ctx,s)),
      ],
    ));

Future<void> remoteAllocate(BuildContext context, WidgetRef ref, String eventId, Vehicle vehicle, String dayId) =>
  _withGuard(context, ref, eventId, () async {
    if (!_authorized(ref,eventId)) return;
    final snapshot = _snapshot(ref,eventId);
    final current = snapshot?.vehicle(vehicle.id);
    if (snapshot == null || current == null) { await _unavailable(context); return; }
    final chosen = await _pickPassenger(context,snapshot.free(dayId,current.id),'Alocar passageiro');
    if (!context.mounted || chosen == null) return;
    final stop = current.stops.isEmpty ? null : await _pickStop(context,current);
    if (!context.mounted || (current.stops.isNotEmpty && stop == null) || !_authorized(ref,eventId)) return;
    final result = await ref.read(allocationsRepositoryProvider).allocate(
      passengerId: chosen.id, vehicleId: current.id, dayId: dayId, stopId: stop?.id);
    await _refreshResult(context,ref,eventId,result);
  });

Future<void> remoteRelocate(BuildContext context, WidgetRef ref, String eventId, Allocation anchor) =>
  _withGuard(context, ref, eventId, () async {
    if (!_authorized(ref,eventId)) return;
    final snapshot = _snapshot(ref,eventId);
    final current = snapshot?.current(anchor.id);
    if (snapshot == null || current == null) { await _unavailable(context); return; }
    final group = snapshot.group(current);
    if (group == null) { await _unavailable(context); return; }
    final target = await showModalBottomSheet<Vehicle>(context: context, builder: (ctx) => ListView(
      children: [
        const ListTile(title: Text('Mover para')),
        for (final v in snapshot.vehicles.where((v) => v.id != current.vehicleId))
          ListTile(title: Text(v.name), onTap: () => Navigator.pop(ctx,v)),
      ],
    ));
    if (target == null || !context.mounted) return;
    final stop = target.stops.isEmpty ? null : await _pickStop(context,target);
    if (!context.mounted || (target.stops.isNotEmpty && stop == null)) return;
    final confirmed = await confirmDialog(context,
      'Realocar ${snapshot.names(group)} para ${target.name}? O histórico original será preservado.',
      title: 'Confirmar realocação');
    if (!context.mounted || !confirmed || !_authorized(ref,eventId)) return;
    final result = await ref.read(allocationsRepositoryProvider).relocateGroup(
      allocationIds: group.map((a)=>a.id).toList(), targetVehicleId: target.id,
      targetStopId: stop?.id, confirmed: true);
    await _refreshResult(context,ref,eventId,result);
  });

Future<void> remoteDesist(BuildContext context, WidgetRef ref, String eventId, Allocation anchor) =>
  _withGuard(context, ref, eventId, () async {
    if (!_authorized(ref,eventId,desistVehicle:anchor.vehicleId)) return;
    final snapshot = _snapshot(ref,eventId);
    final current = snapshot?.current(anchor.id);
    final vehicle = snapshot?.vehicle(anchor.vehicleId);
    final passenger = snapshot?.passenger(anchor.passengerId);
    if (snapshot == null || current == null || vehicle == null || passenger == null) {
      await _unavailable(context); return;
    }
    final group = passenger.category == PassengerCategory.colo ? [current] : snapshot.group(current);
    if (group == null) { await _unavailable(context); return; }
    final canSubstitute = group.length == 1 && _authorized(ref,eventId);
    final choice = await showDialog<String>(context: context,builder: (ctx)=>AlertDialog(
      title: const Text('Registrar desistência'),
      content: Text(group.length > 1
        ? 'Confirmar desistência coletiva de ${snapshot.names(group)}?'
        : 'Registrar desistência de ${passenger.name}? O pagamento e o histórico serão preservados.'),
      actions: [
        TextButton(onPressed:()=>Navigator.pop(ctx), child:const Text('Cancelar')),
        OutlinedButton(onPressed:()=>Navigator.pop(ctx,'desist'), child:Text(canSubstitute ? 'Vaga seca' : 'Confirmar desistência')),
        if (canSubstitute) FilledButton(onPressed:()=>Navigator.pop(ctx,'sub'),child:const Text('Com substituto')),
      ],
    ));
    if (!context.mounted || choice == null || !_authorized(ref,eventId,desistVehicle:current.vehicleId)) return;
    final repo = ref.read(allocationsRepositoryProvider);
    if (choice == 'sub') {
      if (!_authorized(ref,eventId)) return;
      final options = snapshot.free(current.dayId,vehicle.id);
      final transfers = <String,List<Allocation>>{};
      final descriptions = <String,String>{};
      final transferRepo = repo is RemoteAllocationSubstitution ? repo as RemoteAllocationSubstitution : null;
      if (transferRepo != null) {
        for (final a in snapshot.allocations.where((a) => a.isActive &&
            a.dayId == current.dayId && a.vehicleId != current.vehicleId)) {
          final p = snapshot.passenger(a.passengerId);
          final source = snapshot.vehicle(a.vehicleId);
          final members = snapshot.group(a);
          if (p == null || source == null || members == null) continue;
          options.add(p);
          transfers[p.id] = members;
          descriptions[p.id] = '${p.category.label} · ${source.name} · transferir';
        }
      }
      options.sort((a,b)=>a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      final chosen = await _pickPassenger(context,options,
        'Selecione um substituto já cadastrado e quitado', details: descriptions);
      if (chosen == null || !context.mounted) return;
      final stop = vehicle.stops.isEmpty ? null : await _pickStop(context,vehicle);
      if (!context.mounted || (vehicle.stops.isNotEmpty && stop == null)) return;
      final transfer = transfers[chosen.id];
      final ok = await confirmDialog(context,
        'Substituir ${passenger.name} por ${chosen.name}? '
        '${transfer == null ? '' : 'Transferir também o grupo: ${snapshot.names(transfer)}. '}'
        'Os pagamentos não serão transferidos.');
      if (!ok || !context.mounted || !_authorized(ref,eventId)) return;
      final result = transfer != null && transferRepo != null
        ? await transferRepo.substituteWithRelocation(
            allocationId: current.id, substitutePassengerId: chosen.id,
            substituteAllocationIds: transfer.map((a)=>a.id).toList(),
            stopId: stop?.id, confirmed: true)
        : await repo.markDesisted(allocationId:current.id,
            substitute:PassengerDraft(id:chosen.id,name:chosen.name,category:chosen.category,dayIds:[current.dayId]),
            substituteStopId:stop?.id);
      await _refreshResult(context,ref,eventId,result);
      return;
    }
    final result = group.length > 1
      ? await repo.markDesistedGroup(allocationIds:group.map((a)=>a.id).toList(),confirmed:true)
      : await repo.markDesisted(allocationId:current.id);
    await _refreshResult(context,ref,eventId,result);
  });

Future<void> remoteEditStop(BuildContext context, WidgetRef ref, String eventId, Allocation anchor) =>
  _withGuard(context, ref, eventId, () async {
    if (!_authorized(ref,eventId)) return;
    final snapshot = _snapshot(ref,eventId);
    final current = snapshot?.current(anchor.id);
    final vehicle = snapshot?.vehicle(anchor.vehicleId);
    if (current == null || vehicle == null) { await _unavailable(context); return; }
    final selection = await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(
      title: const Text('Editar ponto de parada'),
      content: SizedBox(width:420,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        ListTile(title:const Text('Nenhum ponto específico'),onTap:()=>Navigator.pop(ctx,'')),
        for(final stop in vehicle.stops)
          ListTile(title:Text(stop.name),trailing:stop.id==current.stopId?const Icon(Icons.check):null,
            onTap:()=>Navigator.pop(ctx,stop.id)),
      ]))),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Cancelar'))],
    ));
    if (!context.mounted || selection == null || !_authorized(ref,eventId)) return;
    final selectedName = selection.isEmpty ? 'Nenhum ponto específico' :
        vehicle.stops.where((s) => s.id == selection).firstOrNull?.name;
    if (selectedName == null) return;
    final confirmed = await confirmDialog(context, 'Alterar ponto de embarque para $selectedName?');
    if (!context.mounted || !confirmed || !_authorized(ref,eventId)) return;
    final result = await ref.read(allocationsRepositoryProvider).updateAllocationStop(
      allocationId:current.id,stopId:selection.isEmpty?null:selection);
    await _refreshResult(context,ref,eventId,result);
  });
