import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../domain/entities/cleanup_entities.dart';
import '../cubit/category_cleanup_cubit.dart';
import '../cubit/category_cleanup_state.dart';
import 'ai_action_button.dart';
import 'cleanup_pickers.dart';

enum _Action { rename, merge, move, makeTopLevel }

/// Types and subtypes: rename, merge, move, and AI merge suggestions.
class CategoriesTab extends StatelessWidget {
  const CategoriesTab({super.key, required this.data});

  final CleanupData data;

  CategoryCleanupCubit get _cubit => getIt<CategoryCleanupCubit>();

  @override
  Widget build(BuildContext context) {
    final merges = data.merges;
    return ListView(
      padding: EdgeInsets.fromLTRB(16.w, 12.h, 16.w, 32.h),
      children: [
        AiActionButton(label: 'cleanup.suggest_merges', onPressed: _cubit.suggestMerges),
        if (merges != null)
          SuggestionList(
            lines: [
              for (final m in merges)
                (
                  title: 'cleanup.merge_line'.tr(namedArgs: {
                    'from': m.fromIds.map(data.pathOf).join(', '),
                    'into': data.pathOf(m.intoId),
                  }),
                  subtitle: m.reason,
                ),
            ],
            accepted: data.acceptedMerges,
            onToggle: _cubit.toggleMerge,
            onApply: _cubit.applyMerges,
            onDismiss: _cubit.dismissMerges,
          ),
        for (final parent in data.topLevel) ...[
          _tile(context, parent),
          for (final child in data.childrenOf(parent.id)) _tile(context, child),
        ],
      ],
    );
  }

  Widget _tile(BuildContext context, CleanupCategory c) {
    final cs = context.theme.colorScheme;
    final sub = !c.isTopLevel;
    return Card(
      margin: EdgeInsets.only(bottom: 8.h, left: sub ? 28.w : 0),
      color: sub ? cs.surfaceContainerLow : cs.surfaceContainer,
      elevation: 0,
      child: ListTile(
        leading: sub ? Icon(Icons.subdirectory_arrow_right, size: 18.r) : Icon(Icons.folder_outlined, color: Color(c.color)),
        title: Text(c.title, style: context.theme.textTheme.bodyLarge),
        subtitle: Text(
          '${'cleanup.expenses'.tr(namedArgs: {'count': '${c.expenseCount}'})} · ₹${c.totalAmount.toStringAsFixed(0)}',
          style: context.theme.textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
        trailing: PopupMenuButton<_Action>(
          onSelected: (action) => _onAction(context, c, action),
          itemBuilder: (_) => [
            PopupMenuItem(value: _Action.rename, child: Text('cleanup.rename'.tr())),
            PopupMenuItem(value: _Action.merge, child: Text('cleanup.merge_into'.tr())),
            // Only two levels: a category with subcategories stays on top.
            if (sub || data.childrenOf(c.id).isEmpty)
              PopupMenuItem(value: _Action.move, child: Text('cleanup.move_under'.tr())),
            if (sub) PopupMenuItem(value: _Action.makeTopLevel, child: Text('cleanup.make_top_level'.tr())),
          ],
        ),
      ),
    );
  }

  Future<void> _onAction(BuildContext context, CleanupCategory c, _Action action) async {
    switch (action) {
      case _Action.rename:
        final name = await askForName(context, c.title);
        if (name != null && name.trim() != c.title) await _cubit.rename(c.id, name);
      case _Action.merge:
        if (!context.mounted) return;
        final into = await pickCategory(
          context,
          categories: data.categories,
          // Not itself, and not one of its own subcategories (they go with it).
          exclude: {c.id, ...data.childrenOf(c.id).map((x) => x.id)},
        );
        if (into != null) await _cubit.merge(fromIds: [c.id], intoId: into);
      case _Action.move:
        if (!context.mounted) return;
        final parent = await pickCategory(
          context,
          categories: data.categories,
          exclude: {c.id, ?c.parentId},
          topLevelOnly: true,
        );
        if (parent != null) await _cubit.move(c.id, parentId: parent);
      case _Action.makeTopLevel:
        await _cubit.move(c.id, parentId: null);
    }
  }
}
