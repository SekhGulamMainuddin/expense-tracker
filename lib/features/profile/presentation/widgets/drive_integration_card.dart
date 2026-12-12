import 'package:flutter/material.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:expense_tracker/features/profile/presentation/cubit/profile_cubit.dart';
import 'package:expense_tracker/features/profile/presentation/cubit/profile_state.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../../../core/styles/app_palette.dart';
import '../../../../core/styles/app_texts.dart';

import 'package:expense_tracker/core/di/service_locator.dart';
import 'google_drive_permission_dialog.dart';

class DriveIntegrationCard extends StatelessWidget {
  const DriveIntegrationCard({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return BlocBuilder<ProfileCubit, ProfileState>(
      bloc: getIt<ProfileCubit>(),
      builder: (context, state) {
        final isConnected = state is ProfileLoaded && state.isDriveConnected;

        return Container(
          padding: EdgeInsets.all(24.r),
          decoration: BoxDecoration(
            color: cs.surfaceContainer,
            borderRadius: BorderRadius.circular(12.r),
            boxShadow: [
              BoxShadow(
                color: AppPalette.ambientShadow.withValues(alpha: 0.35),
                blurRadius: 24.r,
                offset: Offset(0, 12.h),
              ),
            ],
          ),
          child: Stack(
            children: [
              Positioned(
                right: -20.w,
                top: -20.h,
                child: Icon(
                  isConnected ? Icons.cloud_done : Icons.cloud_off,
                  size: 100.r,
                  color: (isConnected ? cs.primary : cs.onSurface).withValues(alpha: 0.04),
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _titleRow(context, isConnected),
                  SizedBox(height: 16.h),
                  AppTextBodyMd(
                    isConnected
                        ? 'backup.drive_connected_body'
                        : 'backup.drive_disconnected_body',
                    height: 1.5,
                    color: cs.onSurfaceVariant,
                  ),
                  SizedBox(height: 20.h),
                  _statusRow(context, isConnected),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _titleRow(BuildContext context, bool isConnected) {
    final cs = context.theme.colorScheme;
    return Row(
      children: [
        Container(
          padding: EdgeInsets.all(12.r),
          decoration: BoxDecoration(
            color: (isConnected ? cs.primary : cs.onSurfaceVariant).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12.r),
          ),
          child: Icon(
            isConnected ? Icons.add_to_drive : Icons.drive_eta_outlined,
            color: isConnected ? cs.primary : cs.onSurfaceVariant,
            size: 24.r,
          ),
        ),
        SizedBox(width: 16.w),
        AppTextBodyLg(
          isConnected ? 'Google Drive Connected' : 'Google Drive Backup',
          style: context.theme.textTheme.bodyLarge!.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _statusRow(BuildContext context, bool isConnected) {
    final cs = context.theme.colorScheme;

    return Row(
      children: [
        Container(
          padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 6.h),
          decoration: BoxDecoration(
            color: isConnected
                ? cs.secondaryContainer.withValues(alpha: 0.55)
                : cs.errorContainer.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(9999),
          ),
          child: AppTextLabelSm(
            isConnected ? 'backup.connected' : 'backup.not_connected',
            color: isConnected ? cs.onSecondaryContainer : cs.onErrorContainer,
          ),
        ),
        const Spacer(),
        if (!isConnected)
          TextButton(
            onPressed: () {
              context.showAppAlertDialog(
                content: const GoogleDrivePermissionDialog(),
              );
            },
            child: AppTextLabelMd(
              'backup.enable_now',
              color: cs.primary,
            ),
          ),
      ],
    );
  }
}
