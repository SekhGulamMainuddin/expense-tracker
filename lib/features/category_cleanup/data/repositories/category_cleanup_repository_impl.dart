import 'package:expense_tracker/core/error/result.dart';

import '../../domain/entities/cleanup_entities.dart';
import '../../domain/repositories/category_cleanup_repository.dart';
import '../datasources/category_cleanup_local_data_source.dart';

class CategoryCleanupRepositoryImpl implements CategoryCleanupRepository {
  CategoryCleanupRepositoryImpl(this._local);

  final CategoryCleanupLocalDataSource _local;

  @override
  ResultFuture<List<CleanupCategory>> categories() => _guard(_local.categories);

  @override
  ResultFuture<List<DescriptionUsage>> descriptions() => _guard(_local.descriptions);

  @override
  ResultVoid merge({required List<int> fromIds, required int intoId}) =>
      _guard(() => _local.merge(fromIds: fromIds, intoId: intoId));

  @override
  ResultVoid move(int id, {required int? parentId}) => _guard(() => _local.move(id, parentId: parentId));

  @override
  ResultVoid rename(int id, String title) => _guard(() => _local.rename(id, title));

  @override
  ResultVoid reassign(List<CategoryAssignment> assignments) => _guard(() => _local.reassign(assignments));

  ResultFuture<T> _guard<T>(Future<T> Function() body) async {
    try {
      return Success(await body());
    } on StateError catch (e) {
      return Error(DatabaseFailure(e.message));
    } catch (e) {
      return Error(DatabaseFailure('$e'));
    }
  }
}
