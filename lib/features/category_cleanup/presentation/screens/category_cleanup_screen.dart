import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/ai/on_device_ai_cubit.dart';
import 'package:expense_tracker/core/di/cubit_scope.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';

import '../cubit/app_sheet_cubit.dart';
import '../cubit/category_cleanup_cubit.dart';
import '../cubit/category_cleanup_state.dart';
import '../cubit/unreadable_rows_cubit.dart';
import '../widgets/ai_model_card.dart';
import '../widgets/categories_tab.dart';
import '../widgets/descriptions_tab.dart';
import '../widgets/sheet_rows_tab.dart';

/// After an import (and any time from Settings): merge, move and rename
/// categories, re-file descriptions, and fix the rows the import skipped.
/// All of it optional, with or without the on-device AI.
class CategoryCleanupScreen extends StatefulWidget {
  static const routeName = '/category-cleanup';

  const CategoryCleanupScreen({super.key});

  @override
  State<CategoryCleanupScreen> createState() => _CategoryCleanupScreenState();
}

class _CategoryCleanupScreenState extends State<CategoryCleanupScreen> {
  String? _cleanupScope;
  String? _rowsScope;
  String? _appSheetScope;

  CategoryCleanupCubit get _cleanup => getIt<CategoryCleanupCubit>();
  UnreadableRowsCubit get _rows => getIt<UnreadableRowsCubit>();

  @override
  void initState() {
    super.initState();
    _cleanupScope = CubitScope.open<CategoryCleanupCubit>(
      scopeName: 'category_cleanup_scope',
      create: () => CategoryCleanupCubit(getIt(), getIt())..load(),
    );
    _rowsScope = CubitScope.open<UnreadableRowsCubit>(
      scopeName: 'unreadable_rows_scope',
      create: () => UnreadableRowsCubit(getIt(), getIt(), getIt())..load(),
    );
    _appSheetScope = CubitScope.open<AppSheetCubit>(
      scopeName: 'app_sheet_scope',
      create: () => AppSheetCubit(getIt(), getIt())..load(),
    );
    getIt<OnDeviceAiCubit>().load();
  }

  @override
  void dispose() {
    CubitScope.close(_appSheetScope);
    CubitScope.close(_rowsScope);
    CubitScope.close(_cleanupScope);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const AppTextHeadlineSm('cleanup.title'),
          actions: [TextButton(onPressed: () => context.pop(), child: Text('cleanup.done'.tr()))],
          bottom: TabBar(
            tabs: [
              Tab(text: 'cleanup.tab_categories'.tr()),
              Tab(text: 'cleanup.tab_descriptions'.tr()),
              Tab(
                child: BlocBuilder<UnreadableRowsCubit, UnreadableRowsState>(
                  bloc: _rows,
                  builder: (context, state) => Text(switch (state) {
                    RowsLoaded(:final data) when data.rows.isNotEmpty =>
                      '${'cleanup.tab_rows'.tr()} (${data.rows.length})',
                    _ => 'cleanup.tab_rows'.tr(),
                  }),
                ),
              ),
            ],
          ),
        ),
        body: MultiBlocListener(
          listeners: [
            BlocListener<CategoryCleanupCubit, CategoryCleanupState>(
              bloc: _cleanup,
              listener: (context, state) {
                switch (state) {
                  case CleanupNotice(:final message, :final namedArgs):
                    context.showAppSnackBar(message.tr(namedArgs: namedArgs));
                    // Merges and moves change the categories the rows tab offers.
                    _rows.load();
                  case CleanupFailed(:final message):
                    context.showAppSnackBar(message);
                  default:
                    break;
                }
              },
            ),
            BlocListener<UnreadableRowsCubit, UnreadableRowsState>(
              bloc: _rows,
              listener: (context, state) {
                switch (state) {
                  case RowsNotice(:final message):
                    context.showAppSnackBar(message);
                    // A fixed row is a new expense in its category.
                    _cleanup.load();
                  case RowsFailed(:final message):
                    context.showAppSnackBar(message);
                  default:
                    break;
                }
              },
            ),
          ],
          child: Column(
            children: [
              const AiModelCard(),
              _WorkingBar(),
              Expanded(
                child: BlocBuilder<CategoryCleanupCubit, CategoryCleanupState>(
                  bloc: _cleanup,
                  builder: (context, state) => switch (state) {
                    CleanupLoading() => const Center(child: CircularProgressIndicator()),
                    CleanupLoadFailed(:final message) => Center(
                        child: TextButton(onPressed: _cleanup.load, child: Text('$message\n${'common.retry'.tr()}')),
                      ),
                    CleanupLoaded(:final data) => TabBarView(
                        children: [
                          CategoriesTab(data: data),
                          DescriptionsTab(data: data),
                          const SheetRowsTab(),
                        ],
                      ),
                  },
                ),
              ),
              const _CreateAppSheetBar(),
            ],
          ),
        ),
      ),
    );
  }
}

/// A thin progress bar and label while a change applies or the AI thinks.
class _WorkingBar extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return BlocBuilder<CategoryCleanupCubit, CategoryCleanupState>(
      bloc: getIt<CategoryCleanupCubit>(),
      builder: (context, cleanup) => BlocBuilder<UnreadableRowsCubit, UnreadableRowsState>(
        bloc: getIt<UnreadableRowsCubit>(),
        builder: (context, rows) {
          final label = switch ((cleanup, rows)) {
            (CleanupWorking(:final label), _) => label,
            (_, RowsWorking(:final label)) => label,
            _ => null,
          };
          if (label == null) return const SizedBox.shrink();
          return Padding(
            padding: EdgeInsets.fromLTRB(16.w, 8.h, 16.w, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const LinearProgressIndicator(),
                SizedBox(height: 6.h),
                AppTextLabelMd(label, color: cs.onSurfaceVariant),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// The step after tidying up: the app's own copy of the sheet. Shown only
/// while there is an imported sheet without one.
class _CreateAppSheetBar extends StatelessWidget {
  const _CreateAppSheetBar();

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    final cubit = getIt<AppSheetCubit>();
    return BlocConsumer<AppSheetCubit, AppSheetState>(
      bloc: cubit,
      listener: (context, state) {
        switch (state) {
          case AppSheetCreated(:final title):
            context.showAppSnackBar('sheet.app_sheet_created'.tr(namedArgs: {'title': title}));
          case AppSheetFailed(:final message):
            context.showAppSnackBar(message);
          default:
            break;
        }
      },
      builder: (context, state) {
        if (state is AppSheetNotOffered || state is AppSheetCreated) return const SizedBox.shrink();
        return SafeArea(
          top: false,
          child: Container(
            padding: EdgeInsets.fromLTRB(16.w, 12.h, 16.w, 12.h),
            decoration: BoxDecoration(
              color: cs.surfaceContainer,
              border: Border(top: BorderSide(color: cs.outlineVariant)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppTextLabelMd(
                  state is AppSheetCreating ? 'sheet.creating_app_sheet' : 'cleanup.create_app_sheet_hint',
                  color: cs.onSurfaceVariant,
                ),
                SizedBox(height: 8.h),
                if (state is AppSheetCreating)
                  const LinearProgressIndicator()
                else
                  FilledButton.icon(
                    onPressed: cubit.create,
                    icon: Icon(Icons.add_chart, size: 18.r),
                    label: Text('sheet.create_app_sheet'.tr()),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
