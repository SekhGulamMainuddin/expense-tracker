import 'dart:io';

import 'package:expense_tracker/core/database/app_database.dart';

class DeleteAccountLocalDataSource {
  Future<void> deleteLocalDatabaseFile() async {
    final databaseFile = await AppDatabase.getDatabaseFile();
    // With the journal files too, or SQLite could replay them into a new
    // database of the same name.
    for (final file in [databaseFile, for (final s in const ['-journal', '-wal', '-shm']) File('${databaseFile.path}$s')]) {
      if (await file.exists()) await file.delete();
    }
  }
}
