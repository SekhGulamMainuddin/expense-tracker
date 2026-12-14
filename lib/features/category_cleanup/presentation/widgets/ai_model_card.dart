import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/ai/on_device_ai_cubit.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

/// The optional on-device AI: offers the download, shows its progress, and
/// gets out of the way ("Not now", or once it is ready).
class AiModelCard extends StatelessWidget {
  const AiModelCard({super.key});

  OnDeviceAiCubit get _cubit => getIt<OnDeviceAiCubit>();

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return BlocBuilder<OnDeviceAiCubit, OnDeviceAiState>(
      bloc: _cubit,
      builder: (context, state) {
        final Widget body;
        switch (state) {
          case AiChecking() || AiDismissed():
            return const SizedBox.shrink();
          case AiReady(:final name):
            body = AppTextLabelMd('cleanup.ai_ready', namedArgs: {'name': name}, color: cs.onSurfaceVariant);
          case AiDownloading(:final name, :final percent):
            body = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppTextLabelMd('cleanup.ai_downloading', namedArgs: {'name': name, 'percent': '$percent'}),
                SizedBox(height: 8.h),
                LinearProgressIndicator(value: percent / 100, borderRadius: BorderRadius.circular(4.r)),
              ],
            );
          case AiNotInstalled(:final name, :final downloadSize):
            body = _offer(context, AppTextLabelMd('cleanup.ai_not_installed',
                namedArgs: {'name': name, 'size': downloadSize}, color: cs.onSurfaceVariant), 'cleanup.ai_download');
          case AiDownloadFailed(:final message):
            body = _offer(context, AppTextLabelMd('cleanup.ai_failed', namedArgs: {'message': message}, color: cs.error),
                'cleanup.ai_retry');
        }
        return Container(
          margin: EdgeInsets.fromLTRB(16.w, 12.h, 16.w, 4.h),
          padding: EdgeInsets.all(14.r),
          decoration: BoxDecoration(
            color: cs.surfaceContainer,
            borderRadius: BorderRadius.circular(12.r),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.auto_awesome, size: 20.r, color: cs.primary),
              SizedBox(width: 12.w),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const AppTextTitleMd('cleanup.ai_title'),
                    SizedBox(height: 4.h),
                    body,
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _offer(BuildContext context, Widget text, String action) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          text,
          SizedBox(height: 4.h),
          AppTextLabelSm('cleanup.ai_optional', color: context.theme.colorScheme.onSurfaceVariant),
          SizedBox(height: 8.h),
          Wrap(
            spacing: 8.w,
            children: [
              FilledButton.tonal(onPressed: _cubit.download, child: Text(context.tr(action))),
              TextButton(onPressed: _cubit.dismiss, child: Text(context.tr('cleanup.ai_not_now'))),
            ],
          ),
        ],
      );
}
