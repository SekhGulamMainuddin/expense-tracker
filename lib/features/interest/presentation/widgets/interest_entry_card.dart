import 'package:expense_tracker/core/styles/app_palette.dart';
import 'package:expense_tracker/core/styles/app_texts.dart';
import 'package:expense_tracker/core/utils/ui_extensions.dart';
import 'package:expense_tracker/features/interest/presentation/screens/interest_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';

/// Opens the bank interest screen from Profile.
class InterestEntryCard extends StatelessWidget {
  const InterestEntryCard({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = context.theme.colorScheme;
    return Material(
      color: cs.surfaceContainer,
      borderRadius: BorderRadius.circular(12.r),
      shadowColor: AppPalette.ambientShadow,
      child: InkWell(
        borderRadius: BorderRadius.circular(12.r),
        onTap: () => context.push(InterestScreen.routeName),
        child: Padding(
          padding: EdgeInsets.all(20.r),
          child: Row(
            children: [
              Container(
                padding: EdgeInsets.all(12.r),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12.r),
                ),
                child: Icon(Icons.account_balance_outlined, color: cs.primary, size: 24.r),
              ),
              SizedBox(width: 16.w),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppTextBodyLg('interest.title',
                        style: context.theme.textTheme.bodyLarge!.copyWith(fontWeight: FontWeight.w600)),
                    SizedBox(height: 2.h),
                    AppTextLabelMd('interest.entry_subtitle', color: cs.onSurfaceVariant),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: cs.onSurfaceVariant, size: 24.r),
            ],
          ),
        ),
      ),
    );
  }
}
