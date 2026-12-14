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
    getIt<OnDeviceAiCubit>().load();
  }

  @override
  void dispose() {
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
