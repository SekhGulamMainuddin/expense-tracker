import 'package:expense_tracker/core/error/result.dart';
import 'package:expense_tracker/features/auth/domain/auth_repository.dart';
import 'package:expense_tracker/features/backup/domain/repositories/backup_repository.dart';
import 'package:expense_tracker/features/interest/data/datasources/interest_notifier.dart';
import 'package:expense_tracker/features/interest/domain/entities/interest_quarter.dart';
import 'package:expense_tracker/features/profile/data/datasources/delete_account_local_data_source.dart';
import 'package:expense_tracker/features/profile/data/repositories/delete_account_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records the order in which account deletion does things.
final steps = <String>[];

class _Backup implements BackupRepository {
  @override
  ResultVoid deleteRemoteBackup() async {
    steps.add('drive');
    return Error(const DriveFailure('offline'));
  }

  @override
  ResultVoid disableAutoBackup() async {
    steps.add('stopJob');
    return const Success(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Auth implements AuthRepository {
  @override
  ResultVoid signOut() async {
    steps.add('signOut');
    return const Success(null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Local extends DeleteAccountLocalDataSource {
  @override
  Future<void> deleteLocalDatabaseFile() async => steps.add('deleteDb');
}

class _Notifier implements InterestNotifier {
  _Notifier({this.fail = false});

  final bool fail;
  List<PlannedReminder>? scheduled = [
    PlannedReminder(quarter: const Quarter(2026, 4), firstAt: DateTime(2026, 12, 31, 10)),
  ];

  @override
  Future<void> replaceAll(List<PlannedReminder> reminders) async {
    steps.add('reminders');
    if (fail) throw Exception('plugin unavailable');
    scheduled = reminders;
  }

  @override
  Future<void> requestPermission() async {}
}

void main() {
  setUp(steps.clear);

  DeleteAccountRepositoryImpl repo(_Notifier notifier) => DeleteAccountRepositoryImpl(
        _Local(),
        _Backup(),
        _Auth(),
        notifier,
        tearDownServices: () async => steps.add('tearDown'),
        startServices: () async => steps.add('start'),
      );

  test('cancels interest reminders before wiping the database', () async {
    final notifier = _Notifier();

    final result = await repo(notifier).deleteAccount();

    expect(result.isSuccess, isTrue);
    expect(notifier.scheduled, isEmpty);
    expect(steps, ['drive', 'stopJob', 'reminders', 'tearDown', 'deleteDb', 'start', 'signOut']);
  });

  test('wiping this phone leaves Drive alone, and rebuilds only after the file is gone', () async {
    final result = await repo(_Notifier()).wipeThisDevice();

    expect(result.isSuccess, isTrue);
    expect(steps, ['stopJob', 'reminders', 'tearDown', 'deleteDb', 'start', 'signOut']);
  });

  test('a failure to cancel reminders does not stop the deletion', () async {
    final result = await repo(_Notifier(fail: true)).deleteAccount();

    expect(result.isSuccess, isTrue);
    expect(steps, ['drive', 'stopJob', 'reminders', 'tearDown', 'deleteDb', 'start', 'signOut']);
  });
}
