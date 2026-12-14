import 'package:expense_tracker/core/ai/on_device_ai_cubit.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

/// An AI action, shown only once the model is ready. The AI never blocks
/// anything and nothing here asks for the download: without the model the
/// button is simply not there and everything works by hand.
class AiActionButton extends StatelessWidget {
  const AiActionButton({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => BlocBuilder<OnDeviceAiCubit, OnDeviceAiState>(
        bloc: getIt<OnDeviceAiCubit>(),
        builder: (context, state) => state is AiReady
            ? Padding(
                padding: EdgeInsets.only(bottom: 12.h),
                child: OutlinedButton.icon(
                  onPressed: onPressed,
                  icon: Icon(Icons.auto_awesome, size: 18.r),
                  label: AppTextBodyMd(label),
                ),
              )
            : const SizedBox.shrink(),
      );
}
