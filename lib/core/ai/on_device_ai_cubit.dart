import 'package:flutter_bloc/flutter_bloc.dart';

import 'local_llm.dart';

sealed class OnDeviceAiState {}

final class AiChecking extends OnDeviceAiState {}

final class AiNotInstalled extends OnDeviceAiState {
  AiNotInstalled(this.name, this.downloadSize);

  final String name;
  final String downloadSize;
}

final class AiDownloading extends OnDeviceAiState {
  AiDownloading(this.name, this.percent);

  final String name;
  final int percent;
}

final class AiReady extends OnDeviceAiState {
  AiReady(this.name);

  final String name;
}

/// Not installed, and the user said "not now": nothing is shown for the
/// rest of this run of the app. The AI is optional everywhere.
final class AiDismissed extends OnDeviceAiState {}

final class AiDownloadFailed extends OnDeviceAiState {
  AiDownloadFailed(this.name, this.downloadSize, this.message);

  final String name;
  final String downloadSize;
  final String message;
}

/// Whether the on-device model is there, and its download. A singleton, so a
/// download carries on (and its progress shows) after leaving the screen.
class OnDeviceAiCubit extends Cubit<OnDeviceAiState> {
  OnDeviceAiCubit(this._llm) : super(AiChecking());

  final LocalLlm _llm;

  Future<void> load() async {
    if (state is AiDownloading) return;
    final installed = await _llm.isInstalled();
    if (isClosed) return;
    if (installed) {
      emit(AiReady(_llm.name));
    } else if (state is! AiDismissed) {
      emit(AiNotInstalled(_llm.name, _llm.downloadSize));
    }
  }

  void dismiss() {
    if (state is AiNotInstalled || state is AiDownloadFailed) emit(AiDismissed());
  }

  Future<void> download() async {
    if (state is AiDownloading || state is AiReady) return;
    emit(AiDownloading(_llm.name, 0));
    final result = await _llm.install(onProgress: (percent) {
      if (!isClosed && state is AiDownloading) emit(AiDownloading(_llm.name, percent));
    });
    if (isClosed) return;
    result.fold(
      (_) => emit(AiReady(_llm.name)),
      (failure) => emit(AiDownloadFailed(_llm.name, _llm.downloadSize, failure.message)),
    );
  }
}
