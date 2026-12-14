import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/cubit_scope.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:expense_tracker/core/widgets/primary_button.dart';
import 'package:expense_tracker/features/category_cleanup/presentation/screens/category_cleanup_screen.dart';
import 'package:expense_tracker/features/sheet_sync/domain/entities/sheet_sync_entities.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/cubit/sheet_import_cubit.dart';
import 'package:expense_tracker/features/sheet_sync/presentation/cubit/sheet_sync_cubit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';

/// One-time import of the sheet's history: pick a category for each
/// frequent description, see what cannot be read, then import.
class SheetImportScreen extends StatefulWidget {
  static const routeName = '/sheet-import';

  const SheetImportScreen({super.key});

  /// Descriptions shown individually; the rest use the fallback category.
  static const shownGroups = 40;

  @override
  State<SheetImportScreen> createState() => _SheetImportScreenState();
}

class _SheetImportScreenState extends State<SheetImportScreen> {
  String? _scope;

  SheetImportCubit get _cubit => getIt<SheetImportCubit>();

  @override
  void initState() {
    super.initState();
    _scope = CubitScope.open<SheetImportCubit>(
      scopeName: 'sheet_import_scope',
      create: () => SheetImportCubit(getIt())..load(),
    );
  }

  @override
  void dispose() {
    CubitScope.close(_scope);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const AppTextHeadlineSm('sheet.import_title')),
      body: BlocConsumer<SheetImportCubit, SheetImportState>(
        bloc: _cubit,
        listener: (context, state) {
          if (state is SheetImportDone) {
            context.showAppSnackBar('sheet.imported'.tr(namedArgs: {'count': '${state.count}'}));
            if (getIt.isRegistered<SheetSyncCubit>()) getIt<SheetSyncCubit>().load();
            // On to the optional clean-up; its "Done" goes back where the
            // import started.
            context.pushReplacement(CategoryCleanupScreen.routeName);
          }
        },
        builder: (context, state) => switch (state) {
          SheetImportLoading() => const _Centered(label: 'sheet.reading', child: CircularProgressIndicator()),
          SheetImportRunning() => const _Centered(label: 'sheet.importing', child: CircularProgressIndicator()),
          SheetImportDone() => const SizedBox.shrink(),
          SheetImportFailed(:final message) => _Centered(
              label: message,
              child: TextButton(onPressed: _cubit.load, child: Text('common.retry'.tr())),
            ),
          SheetImportReady() => _ready(context, state),
        },
      ),
    );
  }

  Widget _ready(BuildContext context, SheetImportReady state) {
    final cs = context.theme.colorScheme;
    final preview = state.preview;
    final shown = preview.groups.take(SheetImportScreen.shownGroups).toList();
    final rest = preview.groups.skip(SheetImportScreen.shownGroups).fold<int>(0, (n, g) => n + g.count);

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.all(20.r),
            children: [
              AppTextBodyMd(
                'sheet.import_summary',
                namedArgs: {
                  'rows': '${preview.readableRows}',
                  'tabs': preview.tabs.join(', '),
                  'matched': '${preview.alreadyInApp}',
                },
                color: cs.onSurfaceVariant,
              ),
              if (preview.unreadable.isNotEmpty)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: AppTextBodyMd('sheet.import_unreadable',
                      namedArgs: {'count': '${preview.unreadable.length}'}, color: cs.error),
                  children: [
                    for (final row in preview.unreadable)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(padding: EdgeInsets.symmetric(vertical: 4.h), child: AppTextLabelMd('$row')),
                      ),
                  ],
                ),
              SizedBox(height: 16.h),
              AppTextTitleMd('sheet.import_categories'),
              SizedBox(height: 8.h),
              for (final group in shown) _groupRow(context, state, group),
              SizedBox(height: 16.h),
              _categoryPicker(
                context,
                label: 'sheet.import_everything_else'.tr(namedArgs: {'count': '$rest'}),
                categories: preview.categories,
                value: state.fallbackCategoryId,
                nullLabel: 'sheet.uncategorized'.tr(),
                onChanged: _cubit.chooseFallback,
              ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.all(20.r),
            child: PrimaryButton(buttonText: 'sheet.import', onPressed: _cubit.runImport),
          ),
        ),
      ],
    );
  }

  Widget _groupRow(BuildContext context, SheetImportReady state, DescriptionGroup group) => _categoryPicker(
        context,
        label: '${group.example}  ×${group.count}',
        categories: state.preview.categories,
        value: state.choices[group.key],
        nullLabel: 'sheet.import_use_fallback'.tr(),
        onChanged: (id) => _cubit.choose(group.key, id),
      );

  Widget _categoryPicker(
    BuildContext context, {
    required String label,
    required List<({int id, String name})> categories,
    required int? value,
    required String nullLabel,
    required ValueChanged<int?> onChanged,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 4.h),
      child: Row(
        children: [
          Expanded(child: AppTextBodyMd(label)),
          SizedBox(width: 12.w),
          Flexible(
            child: DropdownButton<int?>(
              isExpanded: true,
              value: value,
              items: [
                DropdownMenuItem<int?>(value: null, child: Text(nullLabel, overflow: TextOverflow.ellipsis)),
                for (final c in categories)
                  DropdownMenuItem<int?>(value: c.id, child: Text(c.name, overflow: TextOverflow.ellipsis)),
              ],
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.child, required this.label});

  final Widget child;
  final String label;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: EdgeInsets.all(24.r),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [child, SizedBox(height: 16.h), AppTextBodyMd(label, textAlign: TextAlign.center)],
          ),
        ),
      );
}
