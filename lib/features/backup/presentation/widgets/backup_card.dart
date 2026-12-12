import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_dimensions.dart';
import 'package:expense_tracker/core/styles/app_palette.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/date_helper.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:expense_tracker/core/widgets/primary_button.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_frequency.dart';
import 'package:expense_tracker/features/backup/domain/entities/backup_status.dart';
import 'package:expense_tracker/features/backup/presentation/cubit/backup_cubit.dart';
import 'package:expense_tracker/features/backup/presentation/cubit/backup_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';

/// WhatsApp-style backup panel: last backup, size, schedule, and actions.
/// Resolves [BackupCubit] from the scope its screen opened.
class BackupCard extends StatelessWidget {
  const BackupCard({super.key});

  static const _frequencySheetId = 'backup-frequency-sheet';

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return BlocConsumer<BackupCubit, BackupState>(
      bloc: getIt<BackupCubit>(),
      listener: (context, state) {
        switch (state) {
          case BackupNotice(:final message, :final namedArgs):
            context.showAppSnackBar(message.tr(namedArgs: namedArgs));
          case BackupFailed(:final message):
            context.showAppSnackBar(message);
          default:
            break;
        }
      },
      builder: (context, state) {
        return Container(
          width: double.infinity,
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
          child: switch (state) {
            BackupLoading() => Center(
                child: Padding(
                  padding: EdgeInsets.all(16.r),
                  child: const CircularProgressIndicator(),
                ),
              ),
            BackupUnavailable(:final message) => AppTextBodyMd(message, color: cs.error),
            BackupLoaded() => _content(context, state),
          },
        );
      },
    );
  }

  Widget _content(BuildContext context, BackupLoaded state) {
    final cs = context.theme.colorScheme;
    final status = state.status;
    final busy = state is BackupUploading || state is BackupRestoring;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(12.r),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12.r),
              ),
              child: Icon(Icons.backup_outlined, color: cs.primary, size: 24.r),
            ),
            SizedBox(width: 16.w),
            AppTextBodyLg(
              'backup.title',
              style: context.theme.textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        SizedBox(height: 20.h),
        _infoRow(context, 'backup.last_backup', _lastBackupText(status)),
        _infoRow(context, 'backup.size_on_drive', BackupCubit.formatBytes(status.totalBackupBytes)),
        _infoRow(
          context,
          'backup.last_upload',
          status.lastSuccessAt == null
              ? '-'
              : status.lastUploadBytes == 0
                  ? 'backup.nothing_changed'.tr()
                  : BackupCubit.formatBytes(status.lastUploadBytes),
        ),
        if (status.pendingChanges > 0)
          _infoRow(
            context,
            'backup.not_backed_up',
            'backup.changes'.plural(status.pendingChanges),
          ),
        SizedBox(height: 8.h),
        Divider(color: cs.outlineVariant.withValues(alpha: 0.5)),
        InkWell(
          onTap: busy ? null : () => _openFrequencySheet(context, status.frequency),
          borderRadius: BorderRadius.circular(8.r),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 12.h),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppTextBodyMd(
                        'backup.frequency_label',
                        style: context.theme.textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                      ),
                      SizedBox(height: 2.h),
                      AppTextLabelMd(_frequencyKey(status.frequency), color: cs.primary),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, color: cs.onSurfaceVariant, size: 24.r),
              ],
            ),
          ),
        ),
        Divider(color: cs.outlineVariant.withValues(alpha: 0.5)),
        SizedBox(height: 12.h),
        AppTextLabelSm(
          'backup.footnote',
          color: cs.onSurfaceVariant,
          style: context.theme.textTheme.labelSmall!.copyWith(height: 1.45),
        ),
        SizedBox(height: 20.h),
        if (busy) ...[
          LinearProgressIndicator(borderRadius: BorderRadius.circular(4.r)),
          SizedBox(height: 8.h),
          AppTextLabelMd(
            state is BackupRestoring ? 'backup.restoring' : 'backup.backing_up',
            color: cs.onSurfaceVariant,
          ),
        ] else
          Column(
            children: [
              PrimaryButton(
                buttonText: 'backup.back_up_now',
                onPressed: () => getIt<BackupCubit>().backUpNow(),
              ),
              SizedBox(height: 12.h),
              OutlinedButton.icon(
                onPressed: () => _confirmRestore(context),
                icon: Icon(Icons.cloud_download_outlined, size: 18.r),
                label: AppTextBodyMd(
                  'backup.restore',
                  style: context.theme.textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
                  color: cs.primary,
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: cs.primary,
                  side: BorderSide(color: cs.primary.withValues(alpha: 0.3)),
                  shape: RoundedRectangleBorder(borderRadius: AppRadii.full),
                  minimumSize: Size(double.infinity, 52.h),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _infoRow(BuildContext context, String labelKey, String value) {
    final cs = context.theme.colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 6.h),
      child: Row(
        children: [
          Expanded(child: AppTextBodyMd(labelKey, color: cs.onSurfaceVariant)),
          AppTextBodyMd(
            value,
            style: context.theme.textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  String _lastBackupText(BackupStatus status) {
    final at = status.lastSuccessAt;
    if (at == null) return 'backup.never'.tr();
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    return '${DateHelper.formatTransactionDate(at)}, $hh:$mm';
  }

  static String _frequencyKey(BackupFrequency frequency) => 'backup.frequency.${frequency.name}';

  void _openFrequencySheet(BuildContext context, BackupFrequency current) {
    final cs = context.theme.colorScheme;
    context.showAppBottomSheet(
      sheetId: _frequencySheetId,
      title: 'backup.frequency_label',
      customWidget: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in BackupFrequency.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: AppTextBodyLg(_frequencyKey(option)),
              trailing: option == current
                  ? Icon(Icons.check_circle, color: cs.primary, size: 22.r)
                  : Icon(Icons.circle_outlined, color: cs.outlineVariant, size: 22.r),
              onTap: () {
                context.closeAppBottomSheet(sheetId: _frequencySheetId);
                getIt<BackupCubit>().setFrequency(option);
              },
            ),
        ],
      ),
    );
  }

  Future<void> _confirmRestore(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('backup.restore_confirm_title'.tr()),
        content: Text('backup.restore_confirm_body'.tr()),
        actions: [
          TextButton(
            onPressed: () => dialogContext.pop(false),
            child: Text('common.cancel'.tr()),
          ),
          TextButton(
            onPressed: () => dialogContext.pop(true),
            child: Text('backup.restore'.tr()),
          ),
        ],
      ),
    );
    if (confirmed == true) await getIt<BackupCubit>().restore();
  }
}
