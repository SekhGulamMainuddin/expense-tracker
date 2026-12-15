import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_dimensions.dart';
import 'package:expense_tracker/core/styles/app_palette.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/date_helper.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:expense_tracker/core/widgets/primary_button.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/cubit/sheet_sync_cubit.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/cubit/sheet_sync_state.dart';
import 'package:expense_tracker/features/category_cleanup/presentation/screens/category_cleanup_screen.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/screens/sheet_import_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';

/// Google Sheet sync panel on the Profile screen. Resolves [SheetSyncCubit]
/// from the scope its screen opened.
class SheetSyncCard extends StatelessWidget {
  const SheetSyncCard({super.key});

  static const _listSheetId = 'sheet-sync-list';

  SheetSyncCubit get _cubit => getIt<SheetSyncCubit>();

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return BlocConsumer<SheetSyncCubit, SheetSyncState>(
      bloc: _cubit,
      listener: (context, state) {
        switch (state) {
          case SheetSyncLinked():
            context.push(SheetImportScreen.routeName);
          case SheetSyncNotice(:final message, :final namedArgs):
            context.showAppSnackBar(message.tr(namedArgs: namedArgs));
          case SheetSyncFailed(:final message):
            context.showAppSnackBar(message);
          default:
            break;
        }
      },
      builder: (context, state) => Container(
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
          SheetSyncLoading() => const Center(child: CircularProgressIndicator()),
          SheetSyncLoaded() => _content(context, state),
        },
      ),
    );
  }

  Widget _content(BuildContext context, SheetSyncLoaded state) {
    final cs = context.theme.colorScheme;
    final status = state.status;
    final working = state is SheetSyncWorking ? state.label : null;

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
              child: Icon(Icons.table_chart_outlined, color: cs.primary, size: 24.r),
            ),
            SizedBox(width: 16.w),
            Expanded(
              child: AppTextBodyLg(
                status.appSheetTitle ?? status.spreadsheetTitle ?? 'sheet.title',
                style: context.theme.textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        SizedBox(height: 16.h),
        if (!status.isLinked) ...[
          AppTextBodyMd('sheet.not_linked_body', color: cs.onSurfaceVariant),
          SizedBox(height: 20.h),
          _busyOr(context, working, PrimaryButton(
            buttonText: 'sheet.link',
            onPressed: () => _askForLink(context),
          )),
        ] else if (!status.imported) ...[
          AppTextBodyMd('sheet.import_needed_body', color: cs.onSurfaceVariant),
          SizedBox(height: 20.h),
          PrimaryButton(
            buttonText: 'sheet.import',
            onPressed: () => context.push(SheetImportScreen.routeName),
          ),
          SizedBox(height: 8.h),
          _unlinkButton(context),
        ] else if (!status.hasAppSheet) ...[
          AppTextBodyMd('sheet.app_sheet_needed_body', color: cs.onSurfaceVariant),
          SizedBox(height: 20.h),
          _busyOr(
            context,
            working,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PrimaryButton(buttonText: 'sheet.create_app_sheet', onPressed: _cubit.createAppSheet),
                SizedBox(height: 8.h),
                OutlinedButton(
                  onPressed: () => context.push(CategoryCleanupScreen.routeName),
                  child: AppTextBodyMd('cleanup.title'),
                ),
              ],
            ),
          ),
          SizedBox(height: 8.h),
          _unlinkButton(context),
        ] else ...[
          _row(context, 'sheet.imported_from', status.spreadsheetTitle ?? ''),
          _row(context, 'sheet.last_sync', _when(status.lastSyncAt)),
          _row(context, 'sheet.waiting', '${status.pendingChanges}'),
          if (status.lastError != null)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 6.h),
              child: AppTextLabelMd(status.lastError!, color: cs.error),
            ),
          if (status.skippedRows.isNotEmpty)
            _tappableRow(context, 'sheet.unreadable', '${status.skippedRows.length}',
                () => _showSkipped(context, status.skippedRows)),
          if (state.conflicts.isNotEmpty)
            _tappableRow(context, 'sheet.conflicts', '${state.conflicts.length}',
                () => _showConflicts(context, state.conflicts)),
          SizedBox(height: 12.h),
          AppTextLabelSm('sheet.footnote', color: cs.onSurfaceVariant,
              style: context.theme.textTheme.labelSmall!.copyWith(height: 1.45)),
          SizedBox(height: 20.h),
          _busyOr(context, working, PrimaryButton(buttonText: 'sheet.sync_now', onPressed: _cubit.syncNow)),
          SizedBox(height: 8.h),
          _unlinkButton(context),
        ],
      ],
    );
  }

  Widget _busyOr(BuildContext context, String? working, Widget child) {
    if (working == null) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinearProgressIndicator(borderRadius: BorderRadius.circular(4.r)),
        SizedBox(height: 8.h),
        AppTextLabelMd(working, color: context.theme.colorScheme.onSurfaceVariant),
      ],
    );
  }

  Widget _unlinkButton(BuildContext context) => Center(
        child: TextButton(
          onPressed: () => _confirmUnlink(context),
          child: AppTextLabelMd('sheet.unlink', color: context.theme.colorScheme.error),
        ),
      );

  Widget _row(BuildContext context, String label, String value) {
    final cs = context.theme.colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 6.h),
      child: Row(
        children: [
          Expanded(child: AppTextBodyMd(label, color: cs.onSurfaceVariant)),
          AppTextBodyMd(value, style: context.theme.textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _tappableRow(BuildContext context, String label, String value, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8.r),
        child: Row(
          children: [
            Expanded(child: _row(context, label, value)),
            Icon(Icons.chevron_right, size: 20.r, color: context.theme.colorScheme.onSurfaceVariant),
          ],
        ),
      );

  static String _when(DateTime? at) {
    if (at == null) return 'backup.never'.tr();
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    return '${DateHelper.formatTransactionDate(at)}, $hh:$mm';
  }

  Future<void> _askForLink(BuildContext context) async {
    final link = await showDialog<String>(context: context, builder: (_) => const _LinkSheetDialog());
    if (link != null && link.trim().isNotEmpty) await _cubit.connect(link);
  }

  Future<void> _confirmUnlink(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('sheet.unlink_title'.tr()),
        content: Text('sheet.unlink_body'.tr()),
        actions: [
          TextButton(onPressed: () => dialogContext.pop(false), child: Text('common.cancel'.tr())),
          TextButton(onPressed: () => dialogContext.pop(true), child: Text('sheet.unlink'.tr())),
        ],
      ),
    );
    if (confirmed == true) await _cubit.disconnect();
  }

  void _showSkipped(BuildContext context, List<String> rows) {
    context.showAppBottomSheet(
      sheetId: _listSheetId,
      title: 'sheet.unreadable',
      isScrollControlled: true,
      customWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTextBodyMd('sheet.unreadable_body', color: context.theme.colorScheme.onSurfaceVariant),
          SizedBox(height: 12.h),
          for (final row in rows)
            Padding(padding: EdgeInsets.symmetric(vertical: 6.h), child: AppTextBodyMd(row)),
        ],
      ),
    );
  }

  void _showConflicts(BuildContext context, List<SheetConflictEntry> conflicts) {
    final cs = context.theme.colorScheme;
    context.showAppBottomSheet(
      sheetId: _listSheetId,
      title: 'sheet.conflicts',
      isScrollControlled: true,
      customWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTextBodyMd('sheet.conflicts_body', color: cs.onSurfaceVariant),
          for (final c in conflicts) ...[
            Divider(height: 24.h),
            AppTextLabelMd('sheet.kept_app', color: cs.onSurfaceVariant),
            AppTextBodyMd(c.appVersion ?? 'sheet.deleted'.tr()),
            SizedBox(height: 8.h),
            AppTextLabelMd('sheet.sheet_had', color: cs.onSurfaceVariant),
            AppTextBodyMd(c.sheetVersion ?? 'sheet.deleted'.tr()),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () {
                    context.closeAppBottomSheet(sheetId: _listSheetId);
                    _cubit.dismissConflict(c.id);
                  },
                  child: AppTextLabelMd('sheet.keep_app', color: cs.onSurfaceVariant),
                ),
                TextButton(
                  onPressed: () {
                    context.closeAppBottomSheet(sheetId: _listSheetId);
                    _cubit.useSheetVersion(c.id);
                  },
                  child: AppTextLabelMd('sheet.use_sheet', color: cs.primary),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Paste-a-link dialog. Its text field is the only state, kept local.
class _LinkSheetDialog extends StatefulWidget {
  const _LinkSheetDialog();

  @override
  State<_LinkSheetDialog> createState() => _LinkSheetDialogState();
}

class _LinkSheetDialogState extends State<_LinkSheetDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('sheet.link_title'.tr()),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('sheet.link_body'.tr()),
          SizedBox(height: 12.h),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              hintText: 'https://docs.google.com/spreadsheets/d/…',
              border: OutlineInputBorder(borderRadius: AppRadii.md),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => context.pop(), child: Text('common.cancel'.tr())),
        TextButton(onPressed: () => context.pop(_controller.text), child: Text('sheet.link'.tr())),
      ],
    );
  }
}
