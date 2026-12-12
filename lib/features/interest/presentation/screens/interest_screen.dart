import 'package:easy_localization/easy_localization.dart';
import 'package:expense_tracker/core/di/cubit_scope.dart';
import 'package:expense_tracker/core/di/service_locator.dart';
import 'package:expense_tracker/core/styles/app_dimensions.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/date_helper.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:expense_tracker/features/interest/domain/entities/interest_quarter.dart';
import 'package:expense_tracker/features/interest/presentation/cubit/interest_cubit.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';

/// Quarters still to settle, with "Settled" and "Bank delayed", and the
/// history of what was removed.
class InterestScreen extends StatefulWidget {
  static const routeName = '/interest';

  const InterestScreen({super.key, this.highlight});

  /// Quarter a reminder was tapped for.
  final Quarter? highlight;

  @override
  State<InterestScreen> createState() => _InterestScreenState();
}

class _InterestScreenState extends State<InterestScreen> {
  String? _scope;

  InterestCubit get _cubit => getIt<InterestCubit>();

  @override
  void initState() {
    super.initState();
    _scope = CubitScope.open<InterestCubit>(
      scopeName: 'interest_scope',
      create: () => InterestCubit(getIt())..load(),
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
      appBar: AppBar(title: const AppTextHeadlineSm('interest.title')),
      body: BlocConsumer<InterestCubit, InterestState>(
        bloc: _cubit,
        listener: (context, state) {
          switch (state) {
            case InterestNotice(:final message, :final namedArgs):
              context.showAppSnackBar(message.tr(namedArgs: namedArgs));
            case InterestFailed(:final message):
              context.showAppSnackBar(message);
            default:
              break;
          }
        },
        builder: (context, state) => switch (state) {
          InterestLoading() => const Center(child: CircularProgressIndicator()),
          InterestLoaded() => _content(context, state),
        },
      ),
    );
  }

  Widget _content(BuildContext context, InterestLoaded state) {
    final cs = context.theme.colorScheme;
    final byYear = <int, List<InterestQuarter>>{};
    for (final q in state.settled) {
      byYear.putIfAbsent(q.quarter.year, () => []).add(q);
    }
    final total = state.settled.fold<double>(0, (s, q) => s + (q.amount ?? 0));

    return ListView(
      padding: EdgeInsets.all(20.r),
      children: [
        AppTextBodyMd('interest.intro', color: cs.onSurfaceVariant),
        SizedBox(height: 16.h),
        for (final q in state.open) _openCard(context, q, state.now),
        if (state.settled.isNotEmpty) ...[
          SizedBox(height: 16.h),
          Row(
            children: [
              const Expanded(child: AppTextTitleMd('interest.history')),
              AppTextBodyMd('interest.total', namedArgs: {'amount': _money(total)}),
            ],
          ),
          for (final MapEntry(key: year, value: quarters) in byYear.entries) ...[
            SizedBox(height: 12.h),
            Row(
              children: [
                Expanded(child: AppTextBodyLg('$year', style: context.theme.textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600))),
                AppTextBodyMd(_money(quarters.fold<double>(0, (s, q) => s + (q.amount ?? 0))), color: cs.onSurfaceVariant),
              ],
            ),
            for (final q in quarters)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: AppTextBodyMd(q.quarter.label),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppTextBodyMd(_money(q.amount ?? 0)),
                    SizedBox(width: 8.w),
                    Icon(q.inSheet ? Icons.table_chart_outlined : Icons.cloud_upload_outlined,
                        size: 16.r, color: cs.onSurfaceVariant),
                  ],
                ),
              ),
          ],
        ],
      ],
    );
  }

  Widget _openCard(BuildContext context, InterestQuarter q, DateTime now) {
    final cs = context.theme.colorScheme;
    final status = q.statusOn(now);
    final highlighted = widget.highlight == q.quarter;
    final due = DateHelper.formatTransactionDate(q.quarter.dueDate);
    final (message, args) = switch (status) {
      InterestStatus.upcoming => ('interest.status_upcoming', {'date': due}),
      InterestStatus.due => ('interest.status_due', {'date': due}),
      InterestStatus.delayed => (
          'interest.status_delayed',
          {'count': '${q.delays}', 'date': DateHelper.formatTransactionDate(q.remindFrom)},
        ),
      InterestStatus.settled => ('', <String, String>{}),
    };

    return Card(
      margin: EdgeInsets.only(bottom: 12.h),
      shape: RoundedRectangleBorder(
        borderRadius: AppRadii.xl,
        side: highlighted ? BorderSide(color: cs.primary, width: 2) : BorderSide.none,
      ),
      child: Padding(
        padding: EdgeInsets.all(16.r),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppTextBodyLg(q.quarter.label, style: context.theme.textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600)),
            SizedBox(height: 4.h),
            AppTextBodyMd(message, namedArgs: args,
                color: status == InterestStatus.due ? cs.error : cs.onSurfaceVariant),
            SizedBox(height: 12.h),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (status != InterestStatus.upcoming)
                  TextButton(
                    onPressed: () => _cubit.delay(q.quarter),
                    child: AppTextLabelMd('interest.bank_delayed', color: cs.onSurfaceVariant),
                  ),
                SizedBox(width: 8.w),
                FilledButton(
                  onPressed: () => _askAmount(context, q.quarter),
                  child: Text('interest.settled'.tr()),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _money(double v) => '₹${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)}';

  Future<void> _askAmount(BuildContext context, Quarter quarter) async {
    final amount = await showDialog<double>(context: context, builder: (_) => _AmountDialog(quarter: quarter));
    if (amount != null && amount > 0) await _cubit.settle(quarter, amount);
  }
}

/// Amount entry; its text field is the only state, kept local.
class _AmountDialog extends StatefulWidget {
  const _AmountDialog({required this.quarter});

  final Quarter quarter;

  @override
  State<_AmountDialog> createState() => _AmountDialogState();
}

class _AmountDialogState extends State<_AmountDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('interest.settle_title'.tr(namedArgs: {'quarter': widget.quarter.label})),
        content: TextField(
          controller: _controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))],
          decoration: InputDecoration(prefixText: '₹ ', hintText: 'interest.amount_hint'.tr()),
        ),
        actions: [
          TextButton(onPressed: () => context.pop(), child: Text('common.cancel'.tr())),
          TextButton(
            onPressed: () => context.pop(double.tryParse(_controller.text)),
            child: Text('common.save'.tr()),
          ),
        ],
      );
}
