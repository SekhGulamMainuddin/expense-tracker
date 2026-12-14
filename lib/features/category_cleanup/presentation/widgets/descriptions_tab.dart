import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../cubit/category_cleanup_cubit.dart';
import '../cubit/category_cleanup_state.dart';
import 'ai_action_button.dart';
import 'cleanup_pickers.dart';

/// Expenses grouped by description: tap a group to file all of it under
/// another category ("change the type of items").
class DescriptionsTab extends StatefulWidget {
  const DescriptionsTab({super.key, required this.data});

  final CleanupData data;

  @override
  State<DescriptionsTab> createState() => _DescriptionsTabState();
}

class _DescriptionsTabState extends State<DescriptionsTab> {
  /// Starts on what most needs attention after an import.
  bool _onlyUncategorized = true;

  CategoryCleanupCubit get _cubit => getIt<CategoryCleanupCubit>();

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final cs = context.theme.colorScheme;
    final uncategorized = {
      for (final c in data.categories)
        if (c.title == CategoryCleanupCubit.uncategorizedTitle) c.id,
    };
    final shown = data.descriptions.where((u) => !_onlyUncategorized || uncategorized.contains(u.categoryId)).toList();
    final assignments = data.assignments;

    return ListView(
      padding: EdgeInsets.fromLTRB(16.w, 12.h, 16.w, 32.h),
      children: [
        Wrap(
          spacing: 8.w,
          children: [
            ChoiceChip(
              label: Text('cleanup.only_uncategorized'.tr()),
              selected: _onlyUncategorized,
              onSelected: (_) => setState(() => _onlyUncategorized = true),
            ),
            ChoiceChip(
              label: Text('cleanup.all_descriptions'.tr()),
              selected: !_onlyUncategorized,
              onSelected: (_) => setState(() => _onlyUncategorized = false),
            ),
          ],
        ),
        SizedBox(height: 12.h),
        AiActionButton(
          label: 'cleanup.suggest_categories',
          onPressed: shown.isEmpty ? null : () => _cubit.suggestCategories(onlyUncategorized: _onlyUncategorized),
        ),
        if (assignments != null)
          SuggestionList(
            lines: [
              for (final a in assignments)
                (
                  title: '${a.example}  ×${a.count}',
                  subtitle: '${data.pathOf(a.fromCategoryId)}  →  ${data.pathOf(a.toCategoryId)}',
                ),
            ],
            accepted: data.acceptedAssignments,
            onToggle: _cubit.toggleAssignment,
            onApply: _cubit.applyAssignments,
            onDismiss: _cubit.dismissAssignments,
          ),
        if (shown.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 32.h),
            child: AppTextBodyMd('cleanup.no_descriptions', textAlign: TextAlign.center, color: cs.onSurfaceVariant),
          ),
        for (final usage in shown)
          ListTile(
            contentPadding: EdgeInsets.symmetric(horizontal: 4.w),
            title: Text('${usage.example}  ×${usage.count}'),
            subtitle: Text(
              '${data.pathOf(usage.categoryId)} · ₹${usage.totalAmount.toStringAsFixed(0)}',
              style: context.theme.textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            trailing: const Icon(Icons.drive_file_move_outline),
            onTap: () async {
              final to = await pickCategory(context, categories: data.categories, exclude: {usage.categoryId});
              if (to != null) await _cubit.refile(usage, to);
            },
          ),
      ],
    );
  }
}
