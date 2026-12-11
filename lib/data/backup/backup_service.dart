import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as pth;
import 'package:rent_solution/core/storage/key_value_store.dart';
import 'package:rent_solution/data/local/database.dart';
import 'package:rent_solution/data/sync/sync_scopes.dart';

/// Why a backup could not be made or restored.
class BackupException implements Exception {
  /// Creates the exception.
  const BackupException(this.code);

  /// weak_password, wrong_password, corrupt, other_account, not_empty, unsupported.
  final String code;

  @override
  String toString() => 'BackupException($code)';
}

/// What a backup contains.
class BackupInfo {
  /// Creates the description.
  const BackupInfo({
    required this.rows,
    required this.files,
    required this.bytes,
    required this.createdAt,
    required this.orgId,
  });

  /// Database rows.
  final int rows;

  /// Encrypted document files.
  final int files;

  /// Size of the backup file.
  final int bytes;

  /// When it was made.
  final DateTime createdAt;

  /// Organization it belongs to.
  final String orgId;
}

/// Tables saved in a backup (parents first). The sync log is not saved: unsent changes are still marked
/// pending in their records and are sent again after a restore.
const backupTables = <String>[
  'organizations',
  'app_users',
  'memberships',
  'app_settings',
  ...syncTables,
  'audit_logs',
];

/// A password-protected backup file of everything on this phone: records, encrypted documents and the
/// keys. The file can be kept anywhere (Google Drive, email, a computer); without the password it is unreadable.
///
/// Layout: `RSBK1`, 16-byte salt, 4-byte iteration count, then records. Every record is a 4-byte length
/// followed by a 12-byte nonce, the encrypted data and a 16-byte tag (AES-256-GCM, key from the password
/// with PBKDF2-HMAC-SHA256). Record 0 is the manifest (JSON), the others are the document files in manifest order.
class BackupService {
  /// Creates the service. [root] is the app folder that holds `vault/`.
  BackupService({
    required this.db,
    required this.store,
    required this.root,
    required this.uid,
    this.orgId,
  });

  /// Local database.
  final AppDatabase db;

  /// Secure storage (keys).
  final KeyValueStore store;

  /// Folder holding the encrypted document files.
  final Directory root;

  /// The signed-in account.
  final String uid;

  /// Organization (needed to make a backup).
  final String? orgId;

  static const _magic = [0x52, 0x53, 0x42, 0x4B, 0x31]; // "RSBK1"
  static final _gcm = AesGcm.with256bits();

  Future<SecretKey> _key(String password, List<int> salt, int iterations) => Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: iterations,
        bits: 256,
      ).deriveKeyFromPassword(password: password, nonce: salt);

  Future<Uint8List> _seal(SecretKey key, int index, List<int> plain) async {
    final box = await _gcm.encrypt(plain, secretKey: key, aad: utf8.encode('RSBK1|$index'));
    final body = [...box.nonce, ...box.cipherText, ...box.mac.bytes];
    final out = ByteData(4 + body.length)..setUint32(0, body.length);
    return out.buffer.asUint8List()..setRange(4, 4 + body.length, body);
  }

  Future<List<int>> _open(SecretKey key, int index, List<int> body) async {
    if (body.length < 12 + 16) {
      throw const BackupException('corrupt');
    }
    try {
      return await _gcm.decrypt(
        SecretBox(
          body.sublist(12, body.length - 16),
          nonce: body.sublist(0, 12),
          mac: Mac(body.sublist(body.length - 16)),
        ),
        secretKey: key,
        aad: utf8.encode('RSBK1|$index'),
      );
    } on SecretBoxAuthenticationError {
      throw BackupException(index == 0 ? 'wrong_password' : 'corrupt');
    }
  }

  List<String> get _secretNames => ['key_ring_v1_$orgId', 'vault_key_v1', 'member_key_v1_$uid'];

  Future<bool> _tableExists(String name) async => (await db
          .customSelect("SELECT name FROM sqlite_master WHERE type = 'table' AND name = '$name'")
          .get())
      .isNotEmpty;

  /// Writes a backup to [target]. [password] must have at least 8 characters.
  Future<BackupInfo> create(File target, {required String password, int iterations = 210000, DateTime? now}) async {
    final org = orgId;
    if (org == null) {
      throw StateError('No organization to back up.');
    }
    if (password.length < 8) {
      throw const BackupException('weak_password');
    }
    final created = (now ?? DateTime.now()).toUtc();
    final tables = <String, List<Map<String, Object?>>>{};
    var rowCount = 0;
    for (final t in backupTables) {
      if (!await _tableExists(t)) {
        continue;
      }
      final rows = [
        for (final r in await db.customSelect('SELECT * FROM $t').get()) Map<String, Object?>.from(r.data),
      ];
      tables[t] = rows;
      rowCount += rows.length;
    }
    final secrets = <String, String>{};
    for (final n in _secretNames) {
      final value = await store.read(n);
      if (value != null) {
        secrets[n] = value;
      }
    }
    final files = <String>[
      for (final d in tables['documents'] ?? const <Map<String, Object?>>[])
        if (File(pth.join(root.path, d['local_path']! as String)).existsSync()) d['local_path']! as String,
    ];
    final manifest = {
      'v': 1,
      'orgId': org,
      'uid': uid,
      'createdAt': created.toIso8601String(),
      'tables': tables,
      'secrets': secrets,
      'files': files,
    };

    final salt = SecretKeyData.random(length: 16).bytes;
    final key = await _key(password, salt, iterations);
    final temp = File('${target.path}.part');
    final sink = temp.openWrite()
      ..add(_magic)
      ..add(salt)
      ..add((ByteData(4)..setUint32(0, iterations)).buffer.asUint8List())
      ..add(await _seal(key, 0, utf8.encode(jsonEncode(manifest))));
    for (var i = 0; i < files.length; i++) {
      sink.add(await _seal(key, i + 1, await File(pth.join(root.path, files[i])).readAsBytes()));
    }
    await sink.flush();
    await sink.close();
    if (target.existsSync()) {
      await target.delete();
    }
    await temp.rename(target.path);
    return BackupInfo(rows: rowCount, files: files.length, bytes: await target.length(), createdAt: created, orgId: org);
  }

  /// Restores a backup onto an EMPTY phone (no organization yet) for the same account.
  Future<BackupInfo> restore(File source, {required String password}) async {
    if ((await db.customSelect('SELECT COUNT(*) AS c FROM organizations').getSingle()).read<int>('c') > 0) {
      throw const BackupException('not_empty');
    }
    final raf = await source.open();
    try {
      final head = await raf.read(5 + 16 + 4);
      if (head.length < 25 || !_same(head.sublist(0, 5), _magic)) {
        throw const BackupException('unsupported');
      }
      final salt = head.sublist(5, 21);
      final iterations = ByteData.sublistView(head, 21, 25).getUint32(0);
      if (iterations < 1000 || iterations > 5000000) {
        throw const BackupException('corrupt');
      }
      final key = await _key(password, salt, iterations);

      Future<List<int>> record(int index) async {
        final len = await raf.read(4);
        if (len.length < 4) {
          throw const BackupException('corrupt');
        }
        final size = ByteData.sublistView(len).getUint32(0);
        final body = await raf.read(size);
        if (body.length != size) {
          throw const BackupException('corrupt');
        }
        return _open(key, index, body);
      }

      final Map<String, dynamic> manifest;
      try {
        manifest = jsonDecode(utf8.decode(await record(0))) as Map<String, dynamic>;
      } on FormatException {
        throw const BackupException('corrupt');
      }
      if (manifest['v'] != 1) {
        throw const BackupException('unsupported');
      }
      if (manifest['uid'] != uid) {
        throw const BackupException('other_account');
      }
      final files = (manifest['files'] as List<dynamic>).cast<String>();
      for (final f in files) {
        if (pth.isAbsolute(f) || f.contains('..') || !f.startsWith('vault')) {
          throw const BackupException('corrupt');
        }
      }
      // Everything is opened and checked BEFORE anything is written.
      final contents = <List<int>>[for (var i = 0; i < files.length; i++) await record(i + 1)];

      for (var i = 0; i < files.length; i++) {
        final out = File(pth.join(root.path, files[i]));
        await out.parent.create(recursive: true);
        await out.writeAsBytes(contents[i], flush: true);
      }
      for (final entry in (manifest['secrets'] as Map<String, dynamic>).entries) {
        await store.write(entry.key, entry.value as String);
      }

      var rowCount = 0;
      await db.customStatement('PRAGMA foreign_keys = OFF');
      try {
        await db.transaction(() async {
          final tables = manifest['tables'] as Map<String, dynamic>;
          for (final t in backupTables) {
            final rows = tables[t] as List<dynamic>?;
            if (rows == null || !await _tableExists(t)) {
              continue;
            }
            final local = [
              for (final r in await db.customSelect("SELECT name FROM pragma_table_info('$t')").get())
                r.read<String>('name'),
            ];
            for (final raw in rows) {
              final row = Map<String, Object?>.from(raw as Map<String, dynamic>);
              final use = [
                for (final c in local)
                  if (row.containsKey(c)) c,
              ];
              await db.customStatement(
                'INSERT INTO $t (${use.join(', ')}) VALUES (${List.filled(use.length, '?').join(', ')})',
                [for (final c in use) row[c]],
              );
              rowCount++;
            }
          }
        });
      } finally {
        await db.customStatement('PRAGMA foreign_keys = ON');
      }
      return BackupInfo(
        rows: rowCount,
        files: files.length,
        bytes: await source.length(),
        createdAt: DateTime.parse(manifest['createdAt'] as String),
        orgId: manifest['orgId'] as String,
      );
    } finally {
      await raf.close();
    }
  }

  bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}
