import 'package:expense_tracker/features/interest/domain/entities/interest_quarter.dart';
import 'package:expense_tracker/features/interest/domain/repositories/interest_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

sealed class InterestState {}

final class InterestLoading extends InterestState {}

sealed class InterestLoaded extends InterestState {
  InterestLoaded(this.quarters, this.now);

  /// Newest first.
  final List<InterestQuarter> quarters;
  final DateTime now;

  List<InterestQuarter> get open => quarters.where((q) => !q.isSettled).toList().reversed.toList();

  List<InterestQuarter> get settled => quarters.where((q) => q.isSettled).toList();
}

final class InterestIdle extends InterestLoaded {
  InterestIdle(super.quarters, super.now);
}

final class InterestNotice extends InterestLoaded {
  InterestNotice(super.quarters, super.now, this.message, {this.namedArgs});

  final String message;
  final Map<String, String>? namedArgs;
}

final class InterestFailed extends InterestLoaded {
  InterestFailed(super.quarters, super.now, this.message);

  final String message;
}

class InterestCubit extends Cubit<InterestState> {
  InterestCubit(this._repository, {DateTime Function()? clock})
      : _now = clock ?? DateTime.now,
        super(InterestLoading());

  final InterestRepository _repository;
  final DateTime Function() _now;

  Future<List<InterestQuarter>> _quarters() async => (await _repository.quarters()).dataOrNull ?? const [];

  /// Shows what is stored at once, then refreshes from the sheet.
  Future<void> load() async {
    emit(InterestIdle(await _quarters(), _now()));
    final result = await _repository.refresh();
    if (isClosed) return;
    final quarters = await _quarters();
    if (isClosed) return;
    result.fold(
      (_) => emit(InterestIdle(quarters, _now())),
      (failure) => emit(InterestFailed(quarters, _now(), failure.message)),
    );
  }

  Future<void> settle(Quarter quarter, double amount) async {
    final result = await _repository.settle(quarter, amount);
    final quarters = await _quarters();
    if (isClosed) return;
    result.fold(
      (_) => emit(InterestNotice(quarters, _now(), 'interest.settled_notice', namedArgs: {'quarter': quarter.label})),
      (failure) => emit(InterestFailed(quarters, _now(), failure.message)),
    );
  }

  Future<void> delay(Quarter quarter) async {
    final result = await _repository.delay(quarter);
    final quarters = await _quarters();
    if (isClosed) return;
    result.fold(
      (_) => emit(InterestNotice(quarters, _now(), 'interest.delayed_notice')),
      (failure) => emit(InterestFailed(quarters, _now(), failure.message)),
    );
  }
}
