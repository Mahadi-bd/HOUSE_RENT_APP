import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as pth;
import 'package:path_provider/path_provider.dart';
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/backup/backup_service.dart';
import 'package:rent_solution/data/local/open_database.dart';
import 'package:rent_solution/data/repositories/repository_providers.dart';
import 'package:rent_solution/features/auth/data/auth_repository.dart';
import 'package:share_plus/share_plus.dart';

/// When the last backup was made on this phone (null if never).
final backupLastProvider = FutureProvider.autoDispose<DateTime?>((ref) async {
  final ctx = await ref.watch(writeContextProvider.future);
  final text = await const SecureKeyValueStore().read('backup_last_v1_${ctx.orgId}');
  return text == null ? null : DateTime.tryParse(text)?.toLocal();
});

/// Makes a backup file and opens the share menu so it can be saved somewhere safe.
Future<BackupInfo> createBackup(WidgetRef ref, String password) async {
  final ctx = await ref.read(writeContextProvider.future);
  final db = await ref.read(appDatabaseProvider.future);
  final service = BackupService(
    db: db,
    store: const SecureKeyValueStore(),
    root: await getApplicationDocumentsDirectory(),
    uid: ctx.userId,
    orgId: ctx.orgId,
  );
  final now = DateTime.now();
  final stamp = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  final file = File(pth.join((await getTemporaryDirectory()).path, 'rent-solution-backup-$stamp.rsbk'));
  final info = await service.create(file, password: password);
  await const SecureKeyValueStore().write('backup_last_v1_${ctx.orgId}', now.toUtc().toIso8601String());
  ref.invalidate(backupLastProvider);
  await SharePlus.instance.share(
    ShareParams(files: [XFile(file.path)], subject: 'Rent Solution backup $stamp', text: 'Rent Solution backup $stamp'),
  );
  return info;
}

/// Restores a backup file onto this (new, empty) phone for the signed-in account.
Future<BackupInfo> restoreBackup(WidgetRef ref, File file, String password) async {
  final user = ref.read(authRepositoryProvider).currentUser;
  if (user == null) {
    throw const BackupException('other_account');
  }
  final db = await ref.read(appDatabaseProvider.future);
  return BackupService(
    db: db,
    store: const SecureKeyValueStore(),
    root: await getApplicationDocumentsDirectory(),
    uid: user.uid,
  ).restore(file, password: password);
}
