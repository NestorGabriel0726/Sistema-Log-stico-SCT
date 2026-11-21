import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:idb_shim/idb.dart';
import 'package:idb_shim/idb_browser.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

class ReceiptFileInfo {
  final String path;
  final String fileName;
  final int byteLength;
  final Uint8List bytes;
  final String extension;

  const ReceiptFileInfo({
    required this.path,
    required this.fileName,
    required this.byteLength,
    required this.bytes,
    required this.extension,
  });

  int get sizeBytes => byteLength;
  bool get isPdf => extension.toLowerCase() == 'pdf';
  bool get isImage => ['jpg', 'jpeg', 'png'].contains(extension.toLowerCase());
}

/// IndexedDB storage for Web using idb_shim.
class _WebIndexedDb {
  static const _dbName = 'sct_receipts_db';
  static const _storeName = 'receipts';
  static Database? _db;

  static Future<Database> _openDb() async {
    if (_db != null) return _db!;
    final factory = getIdbFactory();
    if (factory == null) {
      throw StateError('IndexedDB factory unavailable');
    }
    _db = await factory.open(
      _dbName,
      version: 1,
      onUpgradeNeeded: (VersionChangeEvent e) {
        e.database.createObjectStore(_storeName);
      },
    );
    return _db!;
  }

  static Future<void> put(String key, Uint8List bytes) async {
    final db = await _openDb();
    final txn = db.transaction(_storeName, 'readwrite');
    final store = txn.objectStore(_storeName);
    await store.put(bytes, key);
    await txn.completed;
  }

  static Future<Uint8List?> get(String key) async {
    final db = await _openDb();
    final txn = db.transaction(_storeName, 'readonly');
    final store = txn.objectStore(_storeName);
    final result = await store.getObject(key) as Uint8List?;
    await txn.completed;
    return result;
  }

  static Future<void> delete(String key) async {
    final db = await _openDb();
    final txn = db.transaction(_storeName, 'readwrite');
    final store = txn.objectStore(_storeName);
    await store.delete(key);
    await txn.completed;
  }
}

class ReceiptStorageService {
  ReceiptStorageService._();
  static final ReceiptStorageService instance = ReceiptStorageService._();

  static const int maxFileSizeBytes = 10 * 1024 * 1024; // 10 MB
  static const allowedExtensions = ['jpg', 'jpeg', 'png', 'pdf'];
  static const _uuid = Uuid();

  static String formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static String? validateFile({
    required String fileName,
    required int byteLength,
  }) {
    final ext = fileName.split('.').last.toLowerCase();
    if (!allowedExtensions.contains(ext)) {
      return 'Formato de arquivo inválido ($ext). Permitidos: JPG, PNG e PDF.';
    }
    if (byteLength > maxFileSizeBytes) {
      return 'O arquivo excede o limite máximo permitido de 10 MB.';
    }
    return null;
  }

  Future<ReceiptFileInfo?> pickReceiptFromFiles() => pickFromFiles();
  Future<ReceiptFileInfo?> pickReceiptFromCamera() => takePhoto();

  static Future<ReceiptFileInfo?> pickFromFiles() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: allowedExtensions,
      );
      if (file == null) return null;
      final bytes = await file.readAsBytes();

      final validationError = validateFile(
        fileName: file.name,
        byteLength: bytes.length,
      );
      if (validationError != null) {
        throw Exception(validationError);
      }

      final savedPath = await saveReceiptLocally(
        fileName: file.name,
        bytes: bytes,
      );

      final ext = file.name.split('.').last.toLowerCase();
      return ReceiptFileInfo(
        path: savedPath,
        fileName: file.name,
        byteLength: bytes.length,
        bytes: bytes,
        extension: ext,
      );
    } catch (e) {
      rethrow;
    }
  }

  static Future<ReceiptFileInfo?> takePhoto() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 85,
      );
      if (picked == null) return null;
      final bytes = await picked.readAsBytes();

      final validationError = validateFile(
        fileName: picked.name,
        byteLength: bytes.length,
      );
      if (validationError != null) {
        throw Exception(validationError);
      }

      final savedPath = await saveReceiptLocally(
        fileName: picked.name,
        bytes: bytes,
      );

      final ext = picked.name.split('.').last.toLowerCase();
      return ReceiptFileInfo(
        path: savedPath,
        fileName: picked.name,
        byteLength: bytes.length,
        bytes: bytes,
        extension: ext,
      );
    } catch (e) {
      rethrow;
    }
  }

  static Future<String> saveReceiptLocally({
    required String fileName,
    required Uint8List bytes,
  }) async {
    final cleanName = fileName.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final uniqueId = _uuid.v4();
    final uniqueFileName = '${uniqueId}_$cleanName';

    if (kIsWeb) {
      final key = 'receipt_$uniqueFileName';
      await _WebIndexedDb.put(key, bytes);
      return key;
    }

    final docDir = await getApplicationDocumentsDirectory();
    final receiptDir = Directory(
      '${docDir.path}${Platform.pathSeparator}sct_receipts',
    );
    if (!await receiptDir.exists()) {
      await receiptDir.create(recursive: true);
    }
    final file = File(
      '${receiptDir.path}${Platform.pathSeparator}$uniqueFileName',
    );
    await file.writeAsBytes(bytes);
    return file.path;
  }

  static Future<Uint8List?> loadReceiptBytes(String path) async {
    if (kIsWeb || path.startsWith('receipt_')) {
      return _WebIndexedDb.get(path);
    }
    try {
      final file = File(path);
      if (await file.exists()) {
        return await file.readAsBytes();
      }
    } catch (_) {}
    return null;
  }

  /// Remove o comprovante do armazenamento local.
  ///
  /// Arquivo inexistente: no-op seguro (sem erro).
  /// Falhas reais de I/O/IndexedDB: propagadas ao chamador.
  static Future<void> deleteReceipt(String path) async {
    if (kIsWeb || path.startsWith('receipt_')) {
      await _WebIndexedDb.delete(path);
      return;
    }
    final file = File(path);
    if (!await file.exists()) {
      return;
    }
    await file.delete();
  }
}
