import 'dart:io';

/// Impede que o processo atual apague [file] e devolve a restauração.
///
/// No Windows, `attrib +R` faz `DeleteFile` falhar.
/// No POSIX, `unlink` exige permissão de escrita no diretório pai. O modo
/// 444 no arquivo não impede o dono de removê-lo se o diretório for gravável.
/// A restauração precisa rodar antes de apagar o diretório temporário.
Future<Future<void> Function()> lockReceiptAgainstDeletion(File file) async {
  if (Platform.isWindows) {
    final result = await Process.run('attrib', ['+R', file.path]);
    if (result.exitCode != 0) {
      throw StateError('attrib +R falhou: ${result.stderr}');
    }
    return () async {
      await Process.run('attrib', ['-R', file.path]);
    };
  }

  final result = await Process.run('chmod', ['555', file.parent.path]);
  if (result.exitCode != 0) {
    throw StateError('chmod 555 falhou: ${result.stderr}');
  }
  return () async {
    await Process.run('chmod', ['755', file.parent.path]);
  };
}
