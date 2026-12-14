import 'package:expense_tracker/core/error/result.dart';
import 'package:flutter_gemma/flutter_gemma.dart';
import 'package:mutex/mutex.dart';

import 'local_llm.dart';

/// Gemma 4 E2B through flutter_gemma (LiteRT-LM).
///
/// Chosen for phones without Gemini Nano (Android AICore), such as the
/// Dimensity 7300 Pro / 8 GB RAM class: about 1–2 GB of RAM while running,
/// GPU first with a CPU fallback. The model is downloaded on demand, never
/// bundled, and the license (Apache 2.0) needs no Hugging Face token.
class GemmaLocalLlm implements LocalLlm {
  GemmaLocalLlm();

  static const _url =
      'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm';
  static const _fileName = 'gemma-4-E2B-it.litertlm';

  /// Prompt plus answer. Prompts are batched to stay well inside this.
  static const maxTokens = 4096;

  final _lock = Mutex();
  InferenceModel? _model;

  @override
  String get name => 'Gemma 4 E2B';

  @override
  String get downloadSize => '2.6 GB';

  @override
  Future<bool> isInstalled() => FlutterGemma.isModelInstalled(_fileName);

  InferenceInstallationBuilder _builder() =>
      FlutterGemma.installModel(modelType: ModelType.gemma4, fileType: ModelFileType.litertlm).fromNetwork(_url);

  @override
  ResultVoid install({required void Function(int percent) onProgress}) async {
    try {
      await _builder().withProgress(onProgress).install();
      return const Success(null);
    } catch (e) {
      return Error(ServerFailure('Could not download the AI model: $e'));
    }
  }

  @override
  ResultFuture<String> generate({required String system, required String prompt}) =>
      _lock.protect(() async {
        try {
          final model = await _load();
          final chat = await model.createChat(
            // Deterministic: the same categories should get the same answer.
            temperature: 0.1,
            topK: 1,
            modelType: ModelType.gemma4,
            isThinking: false,
            systemInstruction: system,
          );
          try {
            await chat.addQueryChunk(Message.text(text: prompt, isUser: true));
            final response = await chat.generateChatResponse();
            return switch (response) {
              TextResponse(:final token) => Success(token),
              _ => Error(ServerFailure('The AI model gave no text answer')),
            };
          } finally {
            await chat.close();
          }
        } catch (e) {
          return Error(ServerFailure('The AI model failed: $e'));
        }
      });

  /// Loads the model into memory once. Installing an installed model only
  /// marks it active (no download), which a fresh app start needs.
  Future<InferenceModel> _load() async {
    if (_model case final model?) return model;
    await _builder().install();
    try {
      return _model = await FlutterGemma.getActiveModel(maxTokens: maxTokens, preferredBackend: PreferredBackend.gpu);
    } catch (_) {
      // Some GPUs (or drivers without OpenCL) cannot run it: the CPU can.
      return _model = await FlutterGemma.getActiveModel(maxTokens: maxTokens, preferredBackend: PreferredBackend.cpu);
    }
  }

  @override
  Future<void> release() => _lock.protect(() async {
        await _model?.close();
        _model = null;
      });
}
