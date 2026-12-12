import 'package:drift/drift.dart';
import 'package:expense_tracker/core/database/app_database.dart';

import '../../domain/entities/interest_quarter.dart';

class InterestLocalDataSource {
  InterestLocalDataSource(this._db);

  final AppDatabase _db;

  Future<List<InterestQuarter>> all() async => [
        for (final r in await (_db.select(_db.interestQuarters)
              ..orderBy([(q) => OrderingTerm.desc(q.year), (q) => OrderingTerm.desc(q.quarter)]))
            .get())
          InterestQuarter(
            quarter: Quarter(r.year, r.quarter),
            amount: r.amount,
            settledAt: r.settledAt,
            remindFrom: r.remindFrom,
            delays: r.delays,
            inSheet: r.inSheet,
          ),
      ];

  Future<InterestQuarter?> get(Quarter quarter) async =>
      (await all()).where((q) => q.quarter == quarter).firstOrNull;

  static const _askedKey = '${AppDatabase.deviceStateKeyPrefix}interest.permissionAsked';

  Future<bool> permissionAsked() async => await _db.keyValueStoreDao.getValue<bool>(_askedKey) ?? false;

  Future<void> markPermissionAsked() => _db.keyValueStoreDao.setValue(_askedKey, true);

  Future<void> save(InterestQuarter q) => _db.into(_db.interestQuarters).insert(
        InterestQuartersCompanion.insert(
          key: q.quarter.key,
          year: q.quarter.year,
          quarter: q.quarter.number,
          amount: Value(q.amount),
          settledAt: Value(q.settledAt),
          remindFrom: q.remindFrom,
          delays: Value(q.delays),
          inSheet: Value(q.inSheet),
        ),
        mode: InsertMode.insertOrReplace,
      );
}
