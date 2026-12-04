import '../../../app/operational_ui_boundary.dart';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/services/receipt_storage_service.dart';
import '../../../core/widgets/receipt_view_modal.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/receipts_repository.dart';
import '../../../domain/repositories/repositories_provider.dart';

/// A receipt belongs to a confirmed payment. Upload failure cannot create
/// another financial transaction, and viewing never uses local files.
class RemotePaymentAttachments extends ConsumerStatefulWidget {
  const RemotePaymentAttachments({super.key,required this.eventId,required this.paymentId,required this.canWrite});
  final String eventId;
  final String paymentId;
  final bool canWrite;
  @override
  ConsumerState<RemotePaymentAttachments> createState()=>_RemotePaymentAttachmentsState();
}
class _RemotePaymentAttachmentsState extends ConsumerState<RemotePaymentAttachments> {
  bool _busy=false;
  bool get _mayWrite=>mounted && OperationalUiBoundary.isCurrent(context) && widget.canWrite && ref.read(eventEffectiveAccessProvider(widget.eventId)).canManagePayments;
  Future<void> _upload(bool camera) async {
    if(_busy||!_mayWrite)return;
    setState(()=>_busy=true);
    try{
      final String fileName;
      final Uint8List bytes;
      if(camera){
        final file=await ImagePicker().pickImage(source:ImageSource.camera,maxWidth:1920,maxHeight:1920,imageQuality:85);
        if(file==null||(!mounted || !OperationalUiBoundary.isCurrent(context))||!_mayWrite)return;
        fileName=file.name;
        bytes=await file.readAsBytes();
      }else{
        final file=await FilePicker.pickFile(type:FileType.custom,allowedExtensions:ReceiptStorageService.allowedExtensions);
        if(file==null||(!mounted || !OperationalUiBoundary.isCurrent(context))||!_mayWrite)return;
        fileName=file.name;
        bytes=await file.readAsBytes();
      }
      if((!mounted || !OperationalUiBoundary.isCurrent(context))||!_mayWrite)return;
      final error=ReceiptStorageService.validateFile(fileName:fileName,byteLength:bytes.length);
      if(error!=null){await showStoreMessage(context,StoreResult.error(error));return;}
      final mime=switch(fileName.split('.').last.toLowerCase()){
        'jpg'||'jpeg'=>'image/jpeg','png'=>'image/png','pdf'=>'application/pdf',_=>'',
      };
      final confirmed=await confirmDialog(context,'Anexar ${fileName} a este pagamento já registrado?');
      if((!mounted || !OperationalUiBoundary.isCurrent(context))||!confirmed||!_mayWrite)return;
      final result=await ref.read(receiptsRepositoryProvider).uploadReceipt(
        eventId:widget.eventId,paymentId:widget.paymentId,fileName:fileName,bytes:bytes,mimeType:mime);
      if((!mounted || !OperationalUiBoundary.isCurrent(context)))return;
      ref.invalidateOperationalPaymentAttachments(widget.paymentId);
      await showStoreMessage(context,result.ok?const StoreResult.ok('Comprovante anexado.'):result);
    }catch(_){
      if((mounted && OperationalUiBoundary.isCurrent(context)))await showStoreMessage(context,const StoreResult.error('Não foi possível anexar o comprovante.'));
    }finally{if((mounted && OperationalUiBoundary.isCurrent(context)))setState(()=>_busy=false);}
  }
  Future<void> _open(RemoteReceiptAttachment attachment) async {
    if(!mounted||!OperationalUiBoundary.isCurrent(context)||_busy||!ref.read(eventEffectiveAccessProvider(widget.eventId)).canViewReceipts)return;
    final repo=ref.read(receiptsRepositoryProvider);
    if(repo is! RemoteReceiptAccess)return;
    setState(()=>_busy=true);
    try{
      final bytes=await (repo as RemoteReceiptAccess).download(attachment);
      if((!mounted || !OperationalUiBoundary.isCurrent(context))||!ref.read(eventEffectiveAccessProvider(widget.eventId)).canViewReceipts)return;
      await ReceiptViewModal.show(context:context,path:attachment.storagePath,fileName:attachment.fileName,bytes:Uint8List.fromList(bytes));
    }catch(_){if((mounted && OperationalUiBoundary.isCurrent(context)))await showStoreMessage(context,const StoreResult.error('Comprovante indisponível.'));}
    finally{if((mounted && OperationalUiBoundary.isCurrent(context)))setState(()=>_busy=false);}
  }
  @override
  Widget build(BuildContext context){
    final access=ref.watch(eventEffectiveAccessProvider(widget.eventId));
    if(!access.isReady||!access.canViewReceipts)return const SizedBox.shrink();
    final data=ref.watchOperational(paymentAttachmentsProvider(widget.paymentId));
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('Comprovantes'),
      if(data.isLoading||_busy)const LinearProgressIndicator(),
      if(data.hasError)TextButton(onPressed:_busy?null:()=>ref.invalidateOperationalPaymentAttachments(widget.paymentId),child:const Text('Recarregar comprovantes'))
      else if(data.hasValue&&!data.isLoading)...[
        if(data.requireValue.isEmpty)const Text('Nenhum comprovante anexado.'),
        for(final receipt in data.requireValue)ListTile(
          contentPadding:EdgeInsets.zero,leading:const Icon(Icons.attach_file),
          title:Text(receipt.fileName),onTap:_busy?null:()=>_open(receipt)),
      ],
      if(widget.canWrite&&access.canManagePayments)Wrap(children:[
        TextButton.icon(onPressed:_busy?null:()=>_upload(false),icon:const Icon(Icons.attach_file),label:const Text('Anexar arquivo')),
        TextButton.icon(onPressed:_busy?null:()=>_upload(true),icon:const Icon(Icons.photo_camera_outlined),label:const Text('Fotografar')),
      ]),
    ]);
  }
}
