import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart' show bigText, tapFeedback;
import 'wk5_widgets.dart' show BonusLine, bonusGreenDark;

/// Design pass (owner request "design"): the worker home's one-row summary strip.
///  * [HomeSummaryStrip]: a green "Bonus this month +₹16" tile (tap = Earnings) and, when something waits, an amber
///    "To do 4" tile (tap = the to-do list). Replaces the separate big bonus line and the big to-do box on the home.
/// Everything wraps at 320 dp and 1.5x text; every tile is a labelled 48 dp+ tap target.
class HomeSummaryStrip extends StatelessWidget {
  const HomeSummaryStrip({super.key, required this.bonus, required this.onBonus, required this.todoCount, this.todoDetail = '', this.onTodo});

  /// Earnings `visit_bonus` (null = not loaded yet: the tile says "+₹20/job").
  final Json? bonus;
  final VoidCallback onBonus;

  /// How many things wait in the to-do list (0 = the tile is hidden and the bonus takes the full width).
  final int todoCount;

  /// "⭐ 4 to rate · 🔧 1 re-fix": read by screen readers (the tile itself only shows the number).
  final String todoDetail;
  final VoidCallback? onTodo;

  @override
  Widget build(BuildContext context) {
    final bonusTile = HomeBonusTile(bonus: bonus, onTap: onBonus);
    if (todoCount <= 0 || onTodo == null) return bonusTile;
    final todo = HomeTodoTile(count: todoCount, detail: todoDetail, onTap: onTodo!);
    // very large text on a narrow phone: one tile per row instead of two squeezed ones
    if (bigText(context, 1.4) && MediaQuery.sizeOf(context).width < 360) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [bonusTile, const SizedBox(height: 8), todo]);
    }
    return IntrinsicHeight(
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(flex: 3, child: bonusTile),
        const SizedBox(width: 8),
        Expanded(flex: 2, child: todo),
      ]),
    );
  }
}

/// Green tile: gift icon, "Bonus this month" and the amount in big bold white ("+₹16"; "+₹20/job" at ₹0).
class HomeBonusTile extends StatelessWidget {
  const HomeBonusTile({super.key, required this.bonus, required this.onTap});
  final Json? bonus;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final value = BonusLine.valueText(l, bonus);
    const white = Colors.white;
    return Semantics(
      key: const ValueKey('bonusTile'),
      button: true,
      label: '${l.wk5BonusHeroTitle}: $value',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(BC.r),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(gradient: LinearGradient(colors: [BC.money, bonusGreenDark])),
          child: InkWell(
            onTap: () {
              tapFeedback();
              onTap();
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 60),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                child: Row(children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
                    child: const Icon(Icons.card_giftcard_rounded, color: white, size: 20),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(l.dsBonusTile, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: context.tt.labelMedium!.copyWith(color: white, fontWeight: FontWeight.w700, height: 1.2)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(value, key: const ValueKey('bonusTileAmount'), maxLines: 1,
                            style: context.tt.headlineMedium!.copyWith(color: white, fontSize: 24, fontWeight: FontWeight.w900, height: 1.15, fontFeatures: BC.tabular)),
                      ),
                    ]),
                  ),
                  const Icon(Icons.chevron_right_rounded, color: white, size: 22),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Amber tile: "To do" and the number of things waiting (customers to rate, re-fix visits, saved jobs...).
class HomeTodoTile extends StatelessWidget {
  const HomeTodoTile({super.key, required this.count, required this.onTap, this.detail = ''});
  final int count;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Semantics(
      key: const ValueKey('todoTile'),
      button: true,
      label: '${l.wkTodoTitle}: $count${detail.isEmpty ? '' : '. $detail'}',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: BC.pendingSoft,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.r), side: const BorderSide(color: BC.pending, width: 1.2)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            tapFeedback();
            onTap();
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
              child: Row(children: [
                const Icon(Icons.checklist_rounded, color: BC.pendingInk, size: 24),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(l.wkTodoTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: context.tt.labelMedium!.copyWith(color: BC.pendingInk, fontWeight: FontWeight.w700, height: 1.2)),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text('$count', key: const ValueKey('todoTileCount'), maxLines: 1,
                          style: context.tt.headlineMedium!.copyWith(color: BC.pendingInk, fontSize: 24, fontWeight: FontWeight.w900, height: 1.15, fontFeatures: BC.tabular)),
                    ),
                  ]),
                ),
                const Icon(Icons.chevron_right_rounded, color: BC.pendingInk, size: 22),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Worker home with no jobs at all: a friendly icon, "No new jobs right now", "We'll notify you…", and a way forward
/// ("Check again"; "Clear filters" too while a chip is on).
class FeedEmptyState extends StatelessWidget {
  const FeedEmptyState({super.key, required this.onCheckAgain, this.onClearFilters});
  final VoidCallback onCheckAgain;
  final VoidCallback? onClearFilters;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Padding(
      key: const ValueKey('feedEmpty'),
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 16),
      child: Column(children: [
        Container(
          width: 96,
          height: 96,
          decoration: const BoxDecoration(color: BC.brandSoft, shape: BoxShape.circle),
          child: const Icon(Icons.notifications_active_outlined, size: 44, color: BC.brandDark),
        ),
        const SizedBox(height: 16),
        Text(l.dsEmptyTitle, textAlign: TextAlign.center, style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(l.dsEmptyBody, textAlign: TextAlign.center, style: context.tt.bodyLarge!.copyWith(color: BC.inkSoft)),
        const SizedBox(height: 20),
        if (onClearFilters != null) ...[
          PrimaryButton(key: const ValueKey('feedEmptyClear'), icon: Icons.filter_alt_off_rounded, label: l.i2ClearFilters, onPressed: onClearFilters),
          const SizedBox(height: 10),
        ],
        SecondaryButton(key: const ValueKey('feedEmptyRetry'), icon: Icons.refresh_rounded, label: l.dsCheckAgain, onPressed: onCheckAgain),
      ]),
    );
  }
}
