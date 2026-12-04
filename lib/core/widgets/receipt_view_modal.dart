import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../services/receipt_storage_service.dart';
import '../../app/operational_ui_boundary.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';

/// Visualização ampliada de comprovante (imagem em tela cheia com zoom/pan;
/// PDF: metadados — o projeto não inclui renderizador de páginas).
class ReceiptViewModal extends StatefulWidget {
  final String path;
  final String? fileName;
  final Uint8List? bytes;

  const ReceiptViewModal({
    super.key,
    required this.path,
    this.fileName,
    this.bytes,
  });

  static Future<void> show({
    required BuildContext context,
    String? path,
    String? filePath,
    String? fileName,
    Uint8List? bytes,
  }) async {
    if (!OperationalUiBoundary.isCurrent(context)) return;
    final effectivePath = filePath ?? path ?? '';
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black87,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (ctx, animation, secondaryAnimation) {
        return ReceiptViewModal(
          path: effectivePath,
          fileName: fileName,
          bytes: bytes,
        );
      },
    );
  }

  @override
  State<ReceiptViewModal> createState() => _ReceiptViewModalState();
}

class _ReceiptViewModalState extends State<ReceiptViewModal> {
  late final Future<Uint8List?> _loadFuture;
  MemoryImage? _memoryImage;

  @override
  void dispose() {
    final image = _memoryImage;
    if (image != null) PaintingBinding.instance.imageCache.evict(image);
    _memoryImage = null;
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _loadFuture = widget.bytes != null
        ? Future<Uint8List?>.value(widget.bytes)
        : ReceiptStorageService.loadReceiptBytes(widget.path);
  }

  @override
  Widget build(BuildContext context) {
    if (!OperationalUiBoundary.isCurrent(context)) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final name =
        widget.fileName ?? widget.path.split('/').last.split('\\').last;
    final isPdf = name.toLowerCase().endsWith('.pdf');
    final bg = isDark ? Colors.black : const Color(0xFF111111);

    return Material(
      color: bg,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                children: [
                  Icon(
                    isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
                    color: isPdf ? AppColors.danger : AppColors.brandLight,
                    size: 22,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      name,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: Colors.white,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Fechar',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Colors.white24),
            Expanded(
              child: FutureBuilder<Uint8List?>(
                future: _loadFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    );
                  }
                  final data = snapshot.data;
                  if (data == null || data.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.broken_image_outlined,
                              size: 48,
                              color: AppColors.danger,
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text(
                              'Comprovante não disponível localmente.',
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: Colors.white,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  if (isPdf) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.picture_as_pdf_rounded,
                              size: 72,
                              color: AppColors.danger,
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text(
                              name,
                              style: theme.textTheme.titleMedium?.copyWith(
                                color: Colors.white,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              'Documento PDF (${(data.length / 1024).toStringAsFixed(1)} KB)',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: Colors.white70,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.md),
                            Text(
                              'Visualização de páginas de PDF não está disponível '
                              'neste aplicativo. Estes são apenas os dados do arquivo, '
                              'não uma visualização do conteúdo.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: Colors.white60,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  final image = _memoryImage ??= MemoryImage(data);
                  return InteractiveViewer(
                    minScale: 0.5,
                    maxScale: 5.0,
                    clipBehavior: Clip.none,
                    child: Center(
                      child: Image(
                        image: image,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.high,
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
