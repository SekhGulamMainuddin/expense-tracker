import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../domain/entities/cleanup_entities.dart';

/// Picks a category from [categories] (subcategories under their parent).
/// Returns its id, or null if dismissed.
Future<int?> pickCategory(
  BuildContext context, {
  required List<CleanupCategory> categories,
  Set<int> exclude = const {},
  bool topLevelOnly = false,
}) {
  final top = categories.where((c) => c.isTopLevel).toList();
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      builder: (_, controller) => ListView(
        controller: controller,
        padding: EdgeInsets.only(bottom: 24.h),
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20.w, 0, 20.w, 8.h),
            child: const AppTextTitleMd('cleanup.pick_target'),
          ),
          for (final parent in top) ...[
            if (!exclude.contains(parent.id))
              ListTile(
                title: Text(parent.title),
                trailing: Text('${parent.expenseCount}'),
                onTap: () => Navigator.pop(sheetContext, parent.id),
              ),
            if (!topLevelOnly)
              for (final child in categories.where((c) => c.parentId == parent.id))
                if (!exclude.contains(child.id))
                  ListTile(
                    contentPadding: EdgeInsets.only(left: 40.w, right: 16.w),
                    leading: Icon(Icons.subdirectory_arrow_right, size: 18.r),
                    title: Text(child.title),
                    trailing: Text('${child.expenseCount}'),
                    onTap: () => Navigator.pop(sheetContext, child.id),
                  ),
          ],
        ],
      ),
    ),
  );
}

Future<String?> askForName(BuildContext context, String current) async {
  final controller = TextEditingController(text: current);
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('cleanup.rename'.tr()),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLength: 50,
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: (value) => Navigator.pop(dialogContext, value),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: Text('common.cancel'.tr())),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text),
          child: Text('cleanup.rename'.tr()),
        ),
      ],
    ),
  );
  controller.dispose();
  return name;
}

/// A ticked list of AI suggestions with Apply / Dismiss.
class SuggestionList extends StatelessWidget {
  const SuggestionList({
    super.key,
    required this.lines,
    required this.accepted,
    required this.onToggle,
    required this.onApply,
    required this.onDismiss,
  });

  final List<({String title, String subtitle})> lines;
  final Set<int> accepted;
  final ValueChanged<int> onToggle;
  final VoidCallback onApply;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return Container(
      margin: EdgeInsets.only(bottom: 16.h),
      padding: EdgeInsets.symmetric(vertical: 8.h),
      decoration: BoxDecoration(
        border: Border.all(color: cs.primary.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(12.r),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 4.h),
            child: Row(
              children: [
                Icon(Icons.auto_awesome, size: 18.r, color: cs.primary),
                SizedBox(width: 8.w),
                const AppTextTitleMd('cleanup.suggestions'),
              ],
            ),
          ),
          if (lines.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 8.h),
              child: AppTextBodyMd('cleanup.no_suggestions', color: cs.onSurfaceVariant),
            ),
          for (var i = 0; i < lines.length; i++)
            CheckboxListTile(
              value: accepted.contains(i),
              onChanged: (_) => onToggle(i),
              title: Text(lines[i].title),
              subtitle: lines[i].subtitle.isEmpty ? null : Text(lines[i].subtitle),
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
            ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 12.w),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onDismiss, child: Text('cleanup.dismiss'.tr())),
                if (lines.isNotEmpty)
                  FilledButton(
                    onPressed: accepted.isEmpty ? null : onApply,
                    child: Text('cleanup.apply_selected'.tr()),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
