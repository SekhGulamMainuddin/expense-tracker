import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../domain/entities/cleanup_entities.dart';
import '../cubit/unreadable_rows_cubit.dart';
import 'ai_action_button.dart';
import 'cleanup_pickers.dart';

/// The sheet rows the import skipped: fix each into a proper expense (the
/// sheet row is rewritten in the normal layout) or ignore it.
class SheetRowsTab extends StatelessWidget {
  const SheetRowsTab({super.key});

  UnreadableRowsCubit get _cubit => getIt<UnreadableRowsCubit>();

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return BlocBuilder<UnreadableRowsCubit, UnreadableRowsState>(
      bloc: _cubit,
      builder: (context, state) => switch (state) {
        RowsLoading() => const Center(child: CircularProgressIndicator()),
        RowsLoadFailed(:final message) => Center(
            child: Padding(
              padding: EdgeInsets.all(24.r),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    message.contains('No Google Sheet') ? 'cleanup.no_sheet'.tr() : message,
                    textAlign: TextAlign.center,
                  ),
                  TextButton(onPressed: _cubit.load, child: Text('common.retry'.tr())),
                ],
              ),
            ),
          ),
        RowsLoaded(:final data) => ListView(
            padding: EdgeInsets.fromLTRB(16.w, 12.h, 16.w, 32.h),
            children: [
              if (data.rows.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 32.h),
                  child: AppTextBodyMd('cleanup.no_rows', textAlign: TextAlign.center, color: cs.onSurfaceVariant),
                )
              else
                AiActionButton(label: 'cleanup.read_rows', onPressed: _cubit.suggest),
              for (final row in data.rows)
                _RowCard(
                  key: ValueKey(row.identity),
                  row: row,
                  draft: data.drafts[row.identity]!,
                  reason: data.reasons[row.identity],
                  categories: data.categories,
                  busy: state is RowsWorking,
                ),
            ],
          ),
      },
    );
  }
}

class _RowCard extends StatefulWidget {
  const _RowCard({
    super.key,
    required this.row,
    required this.draft,
    required this.reason,
    required this.categories,
    required this.busy,
  });

  final UnreadableSheetRow row;
  final RowFix draft;
  final String? reason;
  final List<CleanupCategory> categories;
  final bool busy;

  @override
  State<_RowCard> createState() => _RowCardState();
}

class _RowCardState extends State<_RowCard> {
  late final _description = TextEditingController(text: widget.draft.description);
  late final _amount = TextEditingController(text: _amountText(widget.draft.amount));

  UnreadableRowsCubit get _cubit => getIt<UnreadableRowsCubit>();

  static String _amountText(double amount) =>
      amount <= 0 ? '' : (amount == amount.roundToDouble() ? amount.toStringAsFixed(0) : '$amount');

  @override
  void didUpdateWidget(_RowCard old) {
    super.didUpdateWidget(old);
    // The AI may have filled the draft in: show it, unless it is what the
    // user just typed.
    if (widget.draft.description != _description.text) _description.text = widget.draft.description;
    if (widget.draft.amount != (double.tryParse(_amount.text) ?? 0)) _amount.text = _amountText(widget.draft.amount);
  }

  @override
  void dispose() {
    _description.dispose();
    _amount.dispose();
    super.dispose();
  }

  void _edit(RowFix draft) => _cubit.edit(widget.row, draft);

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    final text = context.theme.textTheme;
    final row = widget.row;
    final draft = widget.draft;
    final category = widget.categories.where((c) => c.id == draft.categoryId).firstOrNull;
    final canFix = !row.isTotalLine && draft.categoryId != null && draft.amount > 0 && draft.description.trim().isNotEmpty;

    return Card(
      elevation: 0,
      color: cs.surfaceContainer,
      margin: EdgeInsets.only(bottom: 12.h),
      child: Padding(
        padding: EdgeInsets.all(14.r),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('cleanup.row_where'.tr(namedArgs: {'tab': row.tab, 'row': '${row.displayRow}'}),
                style: text.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
            SizedBox(height: 4.h),
            Text('${row.dayLabel.isEmpty ? row.monthLabel : row.dayLabel}  ·  ${row.rawText}'
                '${row.amount == null ? '' : '  ·  ₹${_amountText(row.amount!)}'}',
                style: text.bodyLarge),
            Text('cleanup.row_problem'.tr(namedArgs: {'problem': row.problem}),
                style: text.labelMedium?.copyWith(color: cs.error)),
            if (widget.reason case final reason?)
              Padding(
                padding: EdgeInsets.only(top: 4.h),
                child: Text('cleanup.ai_says'.tr(namedArgs: {'reason': reason}),
                    style: text.labelMedium?.copyWith(color: cs.primary)),
              ),
            if (!row.isTotalLine) ...[
              SizedBox(height: 12.h),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: Icon(Icons.event, size: 18.r),
                      label: Text(DateFormat('d MMM yyyy').format(draft.date)),
                      onPressed: widget.busy
                          ? null
                          : () async {
                              final picked = await showDatePicker(
                                context: context,
                                initialDate: draft.date,
                                firstDate: DateTime(row.year),
                                lastDate: DateTime(row.year, 12, 31),
                              );
                              if (picked != null) _edit(draft.copyWith(date: picked));
                            },
                    ),
                  ),
                  SizedBox(width: 8.w),
                  SizedBox(
                    width: 110.w,
                    child: TextField(
                      controller: _amount,
                      enabled: !widget.busy,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
                      decoration: InputDecoration(labelText: 'cleanup.amount'.tr(), prefixText: '₹', isDense: true),
                      onChanged: (v) => _edit(draft.copyWith(amount: double.tryParse(v) ?? 0)),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 8.h),
              TextField(
                controller: _description,
                enabled: !widget.busy,
                maxLength: 50,
                decoration: InputDecoration(labelText: 'cleanup.description'.tr(), isDense: true, counterText: ''),
                onChanged: (v) => _edit(draft.copyWith(description: v)),
              ),
              SizedBox(height: 8.h),
              OutlinedButton.icon(
                icon: Icon(Icons.folder_outlined, size: 18.r),
                label: Text(category?.title ?? 'cleanup.category'.tr()),
                onPressed: widget.busy
                    ? null
                    : () async {
                        final id = await pickCategory(context, categories: widget.categories);
                        if (id != null) _edit(draft.copyWith(categoryId: id));
                      },
              ),
            ],
            SizedBox(height: 8.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: widget.busy ? null : () => _cubit.ignore(row),
                  child: Text('cleanup.ignore'.tr()),
                ),
                if (!row.isTotalLine)
                  FilledButton(
                    onPressed: widget.busy || !canFix ? null : () => _cubit.fix(row),
                    child: Text('cleanup.fix'.tr()),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
