import 'package:flutter/material.dart';

import '../common/notifications.dart';
import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat2_widgets.dart';
import '../../widgets/imp1_widgets.dart' show UpdatedAgo;
import '../../widgets/job_progress.dart';
import '../../widgets/media.dart';
import '../../widgets/money_widgets.dart';
import '../../widgets/schedule.dart';
import '../../widgets/trust_widgets.dart';
import '../worker/worker_shell.dart' show initials;
import 'booking_extras.dart';
import 'contractor.dart';
import 'finding_worker.dart' show PulseMixin, PulsePainter;

/// Caps primary/secondary buttons at 52dp for every customer screen, whatever the app theme
/// says (merges into the theme's own style, so colours and shapes are untouched).
class CompactButtons extends StatelessWidget {
  const CompactButtons({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    const h = ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.fromHeight(52)));
    return Theme(
      data: t.copyWith(
        filledButtonTheme: FilledButtonThemeData(style: (t.filledButtonTheme.style ?? const ButtonStyle()).merge(h)),
        outlinedButtonTheme: OutlinedButtonThemeData(style: (t.outlinedButtonTheme.style ?? const ButtonStyle()).merge(h)),
      ),
      child: child,
    );
  }
}

/// Route for every customer screen: same as MaterialPageRoute, with [CompactButtons] applied.
MaterialPageRoute<T> customerRoute<T>({required WidgetBuilder builder}) =>
    MaterialPageRoute<T>(builder: (c) => CompactButtons(child: builder(c)));

/// Where a booking lives in the Bookings tabs.
enum BookingGroup { open, ongoing, past }

/// Open = still collecting quotes. Ongoing = anything with a worker that is not finished, plus
/// finished jobs still waiting for the customer's rating (money is held until then).
/// Past = paid/completed and cancelled.
BookingGroup bookingGroup(Json j) {
  if (j['needs_rating'] == true) return BookingGroup.ongoing;
  return switch (j['status']) {
    'open' || 'bidding' => BookingGroup.open,
    'assigned' || 'in_progress' || 'disputed' => BookingGroup.ongoing,
    _ => BookingGroup.past,
  };
}

Json? _assignmentOf(Json j) => (j['detail'] as Json?)?['assignment'] as Json?;

/// Pill (label, colour, background, icon) for a booking row.
(String, Color, Color, IconData) bookingStatus(L l, Json j) {
  if (j['needs_rating'] == true) return (l.statusCompleted, BC.brandDark, BC.brandSoft, Icons.star_rounded);
  return switch (j['status']) {
    'open' => (l.statusOpen, BC.info, BC.infoSoft, Icons.campaign_rounded),
    'bidding' => (l.statusBidding, const Color(0xFF92400E), BC.pendingSoft, Icons.hourglass_top_rounded),
    'assigned' => (l.statusAssigned, BC.money, BC.moneySoft, Icons.handshake_rounded),
    'in_progress' => (l.statusInProgress, BC.info, BC.infoSoft, Icons.construction_rounded),
    'completed' => (l.statusPaid, BC.money, BC.moneySoft, Icons.check_circle_rounded),
    'disputed' => (l.statusDisputed, BC.danger, const Color(0xFFFEE2E2), Icons.gavel_rounded),
    _ => (l.statusCancelled, BC.closed, BC.closedSoft, Icons.block_rounded),
  };
}

/// The one thing the customer should do next on this booking (null = nothing to do).
(String, Color)? bookingNextAction(L l, Json j) {
  final status = j['status'] as String? ?? '';
  final name = j['worker_name'] as String? ?? '';
  if (j['kind'] == 'team') {
    // a contractor's team job: pay the team, settle workers, look at applicants
    final team = (j['team'] as Json?) ?? const <String, dynamic>{};
    final filled = (team['filled'] as num?)?.toInt() ?? 0, bids = (j['bid_count'] as num?)?.toInt() ?? 0;
    if (j['payment_state'] == 'created' && ((j['payment_due_inr'] as num?) ?? 0) > 0) return (l.teamPayNow(inr(j['payment_due_inr'] as num)), BC.brandDark);
    if (((j['to_settle'] as num?) ?? 0) > 0) return (l.teamToSettle((j['to_settle'] as num).toInt()), BC.money);
    if (bids > filled && filled < ((team['headcount'] as num?)?.toInt() ?? 0)) return (l.teamApplicants(bids - filled), BC.money);
    return null;
  }
  final a = _assignmentOf(j);
  final tr = a?['tracking'] as Json?;
  if (j['refix'] == true && status == 'assigned') {
    // scheduled re-fix: what happens next before the worker sets off
    final first = name.split(' ').first;
    switch (j['refix_phase']) {
      case 'waiting_worker':
        return (l.rfHomeWaitWorker(first), BC.info);
      case 'waiting_customer':
        return (l.rfHomeConfirm, BC.brandDark);
      case 'scheduled':
        final when = scheduleText(l, j['refix_slot_start'] as String?, j['refix_slot'] as String?);
        if (when != null) return (l.rfHomeScheduled(when), BC.money);
      case 'support':
        return (l.rfHomeSupport, BC.pendingInk);
    }
  }
  if (j['needs_rating'] == true) return (l.rateNow, BC.brandDark);
  if ((status == 'open' || status == 'bidding') && ((j['bid_count'] as num?) ?? 0) > 0) return (l.viewQuotes, BC.money);
  if ((status == 'open' || status == 'bidding') && j['direct_state'] == 'pending') return (l.directWaiting('${j['direct_worker'] ?? ''}'), BC.info);
  if (status == 'assigned' && j['payment_state'] == 'created') return (l.payToConfirm(name), BC.brandDark);
  if (a != null && a['worker_done_at'] != null && (status == 'assigned' || status == 'in_progress')) return (l.workerSaysDone(name), BC.money);
  if (status == 'assigned' && tr != null && tr['arrived'] != true) return (l.workerOnTheWay(name), BC.info);
  return null;
}

/// One booking: trade icons, locality, status, next action, and either the quote count or
/// the hired worker with the agreed price.
class BookingCard extends StatelessWidget {
  const BookingCard({super.key, required this.job, required this.onTap, this.onHireAgain, this.footer});
  final Json job;
  final VoidCallback onTap;

  /// Extra actions under the card (Past: receipt / bill / warranty; Cancelled: post again).
  final Widget? footer;

  /// Past, completed bookings: "Hire again" opens Post a Job prefilled for the same worker.
  final VoidCallback? onHireAgain;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final trades = ((job['trades'] as List?) ?? const []).cast<String>().toSet().toList();
    final status = job['status'] as String? ?? '';
    final (label, fg, bg, icon) = bookingStatus(l, job);
    final next = bookingNextAction(l, job);
    final isOpen = status == 'open' || status == 'bidding';
    final bids = (job['bid_count'] as num?)?.toInt() ?? 0;
    final worker = job['worker_name'] as String?;
    final price = _assignmentOf(job)?['price_inr'] as num?;

    final isTeam = job['kind'] == 'team';
    final team = (job['team'] as Json?) ?? const <String, dynamic>{};
    final String summary;
    if (isTeam) {
      summary = l.teamFilled((team['filled'] as num?)?.toInt() ?? 0, (team['headcount'] as num?)?.toInt() ?? 0);
    } else if (isOpen) {
      summary = l.workersQuoted(bids);
    } else {
      summary = worker ?? '';
    }
    // Hired + agreed price: "Ramesh · ₹1,200" with the price in the one money style.
    final showPrice = !isTeam && !isOpen && worker != null && price != null;
    final progress = (isTeam || bookingGroup(job) == BookingGroup.past) ? null : jobProgress(l, job);

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(BC.pad), // design pass: the same 16 dp card padding everywhere
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              _TradeIcons(trades: trades),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(trades.map((t) => tradeLabel(l, t)).join(', '),
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Row(children: [
                    const Icon(Icons.place_outlined, size: 16, color: BC.inkSoft),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text('${job['locality'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft, fontSize: 14)),
                    ),
                  ]),
                  ScheduleLine(iso: job['scheduled_for'] as String?, slot: job['time_slot'] as String?),
                ]),
              ),
              const Icon(Icons.chevron_right_rounded, color: BC.inkFaint),
            ]),
            const SizedBox(height: 10),
            // Status pills left, "who + price" right; on a narrow card (or big text) the second group drops to its own line
            // instead of squeezing the worker's name into two short lines.
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 6,
              spacing: 10,
              children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  if (job['refix'] == true) ...[
                    Flexible(child: StatusPill(label: l.refixBadge, color: BC.info, bg: BC.infoSoft, icon: Icons.build_circle_rounded)),
                    const SizedBox(width: 6),
                  ],
                  Flexible(child: StatusPill(label: label, color: fg, bg: bg, icon: icon)),
                ]),
                if (summary.isNotEmpty)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      child: Text(summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: isOpen && bids == 0 ? BC.inkSoft : BC.ink)),
                    ),
                    if (showPrice) ...[const SizedBox(width: 6), MoneyText(price, size: MoneySize.s)],
                  ]),
              ],
            ),
            if (progress != null) ...[const SizedBox(height: 10), JobProgressBar(info: progress)],
            if (next != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(color: next.$2.withValues(alpha: 0.09), borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  Expanded(child: Text(next.$1, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: next.$2))),
                  Icon(Icons.arrow_forward_rounded, size: 18, color: next.$2),
                ]),
              ),
            ],
            if (onHireAgain != null && status == 'completed' && job['hire_again_worker_id'] != null) ...[
              const SizedBox(height: 10),
              SecondaryButton(compact: true, icon: Icons.replay_circle_filled_rounded, label: l.hireAgain, onPressed: onHireAgain),
            ],
            if (footer != null) ...[const SizedBox(height: 10), footer!],
          ]),
        ),
      ),
    );
  }
}

/// Up to three overlapping trade icons (the same icon + colour the worker app uses).
class _TradeIcons extends StatelessWidget {
  const _TradeIcons({required this.trades});
  final List<String> trades;
  @override
  Widget build(BuildContext context) {
    final shown = trades.take(3).toList();
    if (shown.isEmpty) return const SizedBox(width: 48, height: 48);
    return SizedBox(
      width: 48.0 + (shown.length - 1) * 16,
      height: 48,
      child: Stack(children: [
        for (final (i, t) in shown.indexed)
          Positioned(
            left: i * 16.0,
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Color.alphaBlend(TradeStyle.of(t).color.withValues(alpha: 0.14), Colors.white),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: Icon(TradeStyle.of(t).icon, size: 24, color: TradeStyle.of(t).color),
            ),
          ),
      ]),
    );
  }
}

/// Home tab — one dominant action (Post a Job), one secondary (Browse workers), then the
/// bookings that need the customer right now.
class CustomerHomeTab extends StatelessWidget {
  const CustomerHomeTab({
    super.key,
    required this.state,
    required this.jobs,
    required this.failed,
    required this.onReload,
    required this.onOpenJob,
    required this.onPost,
    required this.onBrowse,
    required this.onSeeBookings,
    this.onFinding,
    this.onPostTeam,
    this.onAddBusiness,
    this.onHireAgain,
    this.updatedAt,
  });
  /// When the list behind this tab last loaded ("Updated just now" under the pull-to-refresh).
  final DateTime? updatedAt;
  /// "Hire again" with a favourite worker (worker id): opens Post a Job prefilled, offered to him first.
  final ValueChanged<String>? onHireAgain;
  /// Contractors only: opens the team-job posting flow and switches the home to "sites".
  final VoidCallback? onPostTeam, onAddBusiness;
  final AppState state;
  final List<Json>? jobs;
  final bool failed;
  final Future<void> Function() onReload;
  final ValueChanged<String> onOpenJob;
  final VoidCallback onPost, onBrowse, onSeeBookings;

  /// Opens the live "Finding your worker" screen of an open job (falls back to the job screen).
  final ValueChanged<String>? onFinding;

  List<Widget> _attention(BuildContext context, L l, List<Json> all) {
    final out = <Widget>[];
    for (final j in all.where((j) => j['kind'] != 'team')) {
      final status = j['status'] as String? ?? '';
      final name = j['worker_name'] as String? ?? '';
      final a = _assignmentOf(j);
      final tr = a?['tracking'] as Json?;
      final id = j['id'] as String;
      String? text, action;
      IconData icon = Icons.info_outline_rounded;
      Color color = BC.info;
      if (j['needs_rating'] == true) {
        text = l.rateWorkerBanner(name);
        action = l.rateNow;
        icon = Icons.star_rounded;
        color = BC.brandDark;
      } else if (status == 'assigned' && j['payment_state'] == 'created') {
        text = l.payToConfirm(name);
        action = l.payNow;
        icon = Icons.account_balance_wallet_rounded;
        color = BC.brandDark;
      } else if (a != null && a['worker_done_at'] != null && (status == 'assigned' || status == 'in_progress')) {
        text = l.workerSaysDone(name);
        action = l.workIsDone;
        icon = Icons.task_alt_rounded;
        color = BC.money;
      } else if (status == 'assigned' && tr != null && tr['arrived'] != true) {
        text = l.workerOnTheWay(name);
        action = l.trackWorker(name);
        icon = Icons.two_wheeler_rounded;
        color = BC.info;
      }
      // (open / bidding jobs are the live "Finding your worker" cards, see _finding)
      if (text != null) {
        out.add(_ActionCard(icon: icon, color: color, text: text, action: action, onTap: () => onOpenJob(id)));
      }
    }
    return out;
  }

  /// One live card per job that is still collecting quotes (newest first, at most three): replaces the plain "N workers have quoted" card.
  List<Widget> _finding(List<Json> all) => [
        for (final j in all.where((j) => j['kind'] != 'team' && (j['status'] == 'open' || j['status'] == 'bidding')).take(3))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: FindingCard(job: j, onTap: () => _findingIsYoung(j) ? (onFinding ?? onOpenJob)(j['id'] as String) : onOpenJob(j['id'] as String)),
          ),
      ];

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final name = state.user?.name?.split(' ').first ?? '';
    final all = jobs;
    final finding = all == null ? <Widget>[] : _finding(all);
    final attention = all == null ? <Widget>[] : _attention(context, l, all);
    final contractor = onPostTeam != null;
    final org = state.user?.orgName ?? '';
    final sites = (all ?? const <Json>[]).where((j) => isTeamJob(j) && isActiveSite(j)).toList();
    final hasJobs = all != null && all.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text(contractor && org.isNotEmpty ? org : (name.isEmpty ? l.appName : l.hello(name)), maxLines: 1, overflow: TextOverflow.ellipsis,
            style: context.tt.headlineSmall!.copyWith(fontSize: 20, fontWeight: FontWeight.w800)),
        actions: [NotificationBell(state: state)],
      ),
      body: RefreshIndicator(
        color: BC.brand,
        onRefresh: onReload,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            if (all != null) UpdatedAgo(at: updatedAt),
            // 1. WHAT DO I NEED TO DO NOW? (only when there is something: waiting for payment, work to check, quotes to compare...)
            if (all == null && failed)
              EmptyState(icon: Icons.cloud_off_rounded, text: l.errorNetwork, actions: [PrimaryButton(expand: false, icon: Icons.refresh_rounded, label: l.retry, onPressed: onReload)])
            else if (all == null)
              const SkeletonList(count: 2, itemHeight: 76, padding: EdgeInsets.only(bottom: 8), shrink: true)
            else ...[
              ...finding,
              if (attention.isNotEmpty) ...[
                SectionHeader(l.attentionTitle, padding: const EdgeInsets.fromLTRB(2, 0, 2, 8)),
                ...attention,
                const SizedBox(height: 8),
              ] else if (hasJobs && finding.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(color: BC.moneySoft, borderRadius: BorderRadius.circular(BC.r)),
                  child: Row(children: [
                    const Icon(Icons.check_circle_rounded, color: BC.money),
                    const SizedBox(width: 12),
                    Expanded(child: Text(l.allCaughtUp, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: BC.money))),
                  ]),
                ),
            ],
            if (contractor && org.isEmpty && onAddBusiness != null) ...[
              InfoBanner(icon: Icons.business_rounded, color: BC.info, text: l.bizNameBanner, action: l.bizNameAdd, onTap: onAddBusiness),
              const SizedBox(height: 16),
            ],
            // "First booking: no platform fee" (until used) / contractor 7-day trial
            OfferBannerLoader(state: state),
            // 2. THEN: START SOMETHING NEW
            if (contractor) _PostHero(onTap: onPostTeam!, team: true) else _PostHero(onTap: onPost),
            const SizedBox(height: 12),
            if (contractor) ...[
              SecondaryButton(onPressed: onPost, icon: Icons.add_task_rounded, label: l.postSingleJob),
              const SizedBox(height: 12),
            ],
            SecondaryButton(onPressed: onBrowse, icon: Icons.groups_rounded, label: l.browseWorkers),
            if (onHireAgain != null) YourWorkersRow(state: state, jobs: jobs, onHireAgain: onHireAgain!),
            if (contractor && all != null) ...[
              const SizedBox(height: 20),
              SectionHeader(l.teamSitesTitle, padding: const EdgeInsets.fromLTRB(2, 0, 2, 8)),
              if (sites.isEmpty)
                Container(
                  padding: const EdgeInsets.all(16),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(BC.rMd), border: Border.all(color: BC.line)),
                  child: Text(l.teamNoSites, style: const TextStyle(fontSize: 15, color: BC.inkSoft)),
                )
              else
                for (final j in sites) ...[TeamSiteCard(job: j, onTap: () => onOpenJob(j['id'] as String)), const SizedBox(height: 12)],
            ],
            if (hasJobs) ...[
              const SizedBox(height: 8),
              TextButton.icon(onPressed: onSeeBookings, icon: const Icon(Icons.assignment_outlined), label: Text(l.seeAllBookings)),
            ],
          ],
        ),
      ),
    );
  }
}

/// One thing that needs the customer NOW: big icon, one sentence, one coloured action. The whole card is the button.
class _ActionCard extends StatelessWidget {
  const _ActionCard({required this.icon, required this.color, required this.text, required this.onTap, this.action});
  final IconData icon;
  final Color color;
  final String text;
  final String? action;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AppCard(
          onTap: onTap,
          shadow: true,
          borderColor: color.withValues(alpha: 0.45),
          padding: const EdgeInsets.all(BC.pad),
          child: Row(children: [
            IconBadge(icon, color: color, size: 48, solid: true),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall),
                if (action != null)
                  Text(action!, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.labelLarge!.copyWith(color: color, fontWeight: FontWeight.w800)),
              ]),
            ),
            Icon(Icons.chevron_right_rounded, color: color),
          ]),
        ),
      );
}

/// Compact single-row "Post a Job" button (about 88 dp): icon, title, one-line subtitle, plus.
class _PostHero extends StatelessWidget {
  const _PostHero({required this.onTap, this.team = false});
  final VoidCallback onTap;
  final bool team;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Material(
      key: const ValueKey('postHero'),
      color: BC.brand,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 88),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(16)),
                child: Icon(team ? Icons.groups_rounded : Icons.photo_camera_rounded, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(team ? l.postTeamJob : l.postJob, maxLines: 1, softWrap: false, style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(height: 2),
                  Text(team ? l.postTeamJobSub : l.postJobHeroSub, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: Colors.white.withValues(alpha: 0.92), fontSize: 14)),
                ]),
              ),
              const SizedBox(width: 10),
              Container(
                width: 44,
                height: 44,
                decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                child: const Icon(Icons.add_rounded, color: BC.brand, size: 30),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// True while a job is still "being found" (no quotes yet and under a day old, or quotes but under half an hour old).
bool _findingIsYoung(Json j) {
  final n = (j['bid_count'] as num?)?.toInt() ?? 0;
  final c = DateTime.tryParse('${j['created_at'] ?? ''}')?.toLocal();
  final age = c == null ? Duration.zero : DateTime.now().difference(c);
  return n == 0 ? age <= const Duration(hours: 24) : age <= const Duration(minutes: 30);
}

/// Home: a job that is still collecting quotes. Live pulse dot, "3 quotes so far · posted 12 min ago", opens "Finding your worker".
class FindingCard extends StatefulWidget {
  const FindingCard({super.key, required this.job, required this.onTap});
  final Json job;
  final VoidCallback onTap;
  @override
  State<FindingCard> createState() => _FindingCardState();
}

class _FindingCardState extends State<FindingCard> with SingleTickerProviderStateMixin, PulseMixin<FindingCard> {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final n = (widget.job['bid_count'] as num?)?.toInt() ?? 0;
    final createdAt = DateTime.tryParse('${widget.job['created_at'] ?? ''}')?.toLocal();
    final age = createdAt == null ? Duration.zero : DateTime.now().difference(createdAt);
    final ago = agoText(l, widget.job['created_at'] as String?);
    // Only "Finding…" while the job is young or has no quotes. Old jobs with quotes are a call to action,
    // old jobs without any get tips instead of a spinner that never ends.
    final ready = n > 0 && age > const Duration(minutes: 30);
    final stale = n == 0 && age > const Duration(hours: 24);
    final Color color = ready ? BC.money : (stale ? const Color(0xFFB45309) : BC.brand);
    final String title = ready ? l.fwReadyTitle(n) : (stale ? l.fwStaleTitle : l.fwHeadline);
    final String sub = ready
        ? (ago == null ? l.fwReadySub : '${l.fwReadySub} · $ago')
        : (stale ? (ago == null ? l.fwStaleSub : '${l.fwStaleSub} · $ago') : (ago == null ? l.workersQuoted(n) : l.fwCardSub(n, ago)));
    return AppCard(
      key: ValueKey('finding${widget.job['id']}'),
      onTap: widget.onTap,
      shadow: true,
      borderColor: color.withValues(alpha: 0.5),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        SizedBox(
          width: 44,
          height: 44,
          child: (ready || stale)
              ? IconBadge(ready ? Icons.how_to_reg_rounded : Icons.lightbulb_outline_rounded, color: color, size: 44, solid: true)
              : AnimatedBuilder(animation: pulse, builder: (context, _) => CustomPaint(painter: PulsePainter(pulse.value, BC.brand, core: 6))),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall),
            const SizedBox(height: 2),
            Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: ready ? BC.money : BC.inkSoft, height: 1.3)),
          ]),
        ),
        Icon(Icons.chevron_right_rounded, color: color),
      ]),
    );
  }
}

/// Bookings tab: Open · Ongoing · Past, with a search box and filter chips (status, trade) above the lists.
class CustomerBookingsTab extends StatefulWidget {
  const CustomerBookingsTab({
    super.key,
    required this.jobs,
    required this.failed,
    required this.onReload,
    required this.onOpenJob,
    required this.onPost,
    this.onHireAgain,
    this.onPostAgain,
    this.state,
    this.updatedAt,
  });
  final List<Json>? jobs;
  final bool failed;
  final Future<void> Function() onReload;
  final ValueChanged<String> onOpenJob;
  final VoidCallback onPost;
  final ValueChanged<Json>? onHireAgain; // job -> prefilled Post a Job for the worker who did it
  final ValueChanged<Json>? onPostAgain; // cancelled job -> Post a Job filled in from it

  /// With it, finished bookings show receipt / bill / warranty buttons.
  final AppState? state;
  final DateTime? updatedAt;
  @override
  State<CustomerBookingsTab> createState() => _CustomerBookingsTabState();
}

class _CustomerBookingsTabState extends State<CustomerBookingsTab> {
  final _search = TextEditingController();
  String _q = '';
  String? _status; // action | paid | cancelled | disputed
  String? _trade;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool get _filtering => _q.trim().isNotEmpty || _status != null || _trade != null;

  bool _statusOk(Json j, String code) => switch (code) {
        'action' => j['needs_rating'] == true || bookingNextAction(L.of(context), j) != null,
        'paid' => j['status'] == 'completed' && j['needs_rating'] != true,
        'cancelled' => j['status'] == 'cancelled',
        'disputed' => j['status'] == 'disputed',
        _ => true,
      };

  bool _matches(L l, Json j) {
    if (_trade != null && !((j['trades'] as List?) ?? const []).contains(_trade)) return false;
    if (_status != null && !_statusOk(j, _status!)) return false;
    final q = _q.trim().toLowerCase();
    if (q.isEmpty) return true;
    final hay = [
      for (final t in ((j['trades'] as List?) ?? const []).cast<String>().toSet()) tradeLabel(l, t),
      '${j['locality'] ?? ''}', '${j['city'] ?? ''}', '${j['address'] ?? ''}', '${j['worker_name'] ?? ''}', bookingStatus(l, j).$1,
    ].join(' ').toLowerCase();
    return q.split(RegExp(r'\s+')).every(hay.contains);
  }

  Widget? _footer(Json j, BookingGroup g) {
    final s = widget.state;
    if (g != BookingGroup.past) return null;
    if (j['status'] == 'completed' && s != null && j['kind'] != 'team') {
      return PastBookingActions(state: s, job: j, onOpenJob: () => widget.onOpenJob(j['id'] as String));
    }
    if (j['status'] == 'cancelled' && j['kind'] != 'team' && widget.onPostAgain != null) {
      return SecondaryButton(key: ValueKey('postAgain${j['id']}'), compact: true, icon: Icons.replay_rounded, label: L.of(context).imp1PostAgain, onPressed: () => widget.onPostAgain!(j));
    }
    return null;
  }

  Widget _list(BuildContext context, L l, List<Json>? all, BookingGroup g, String empty) {
    if (all == null) {
      return widget.failed
          ? EmptyState(icon: Icons.cloud_off_rounded, text: l.errorNetwork, actions: [PrimaryButton(expand: false, icon: Icons.refresh_rounded, label: l.retry, onPressed: widget.onReload)])
          : const SkeletonList(count: 4);
    }
    final items = all.where((j) => bookingGroup(j) == g && _matches(l, j)).toList();
    return RefreshIndicator(
      color: BC.brand,
      onRefresh: widget.onReload,
      child: items.isEmpty
          // Every empty list says what to do next.
          ? ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
              if (_filtering)
                EmptyState(
                  icon: Icons.search_off_rounded,
                  text: l.imp1NoMatch,
                  actions: [
                    SecondaryButton(
                        expand: false,
                        icon: Icons.filter_alt_off_rounded,
                        label: l.imp1ClearFilters,
                        onPressed: () => setState(() {
                              _search.clear();
                              _q = '';
                              _status = null;
                              _trade = null;
                            })),
                  ],
                )
              else
                EmptyState(
                  icon: Icons.inbox_outlined,
                  text: empty,
                  actions: [PrimaryButton(expand: false, icon: Icons.add_rounded, label: l.postJob, onPressed: widget.onPost)],
                ),
            ])
          : ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (ctx, i) => BookingCard(
                job: items[i],
                onTap: () => widget.onOpenJob(items[i]['id'] as String),
                onHireAgain: widget.onHireAgain == null ? null : () => widget.onHireAgain!(items[i]),
                footer: g == BookingGroup.past ? _footer(items[i], g) : null,
              ),
            ),
    );
  }

  Widget _filters(L l, List<Json> all) {
    final tradesIn = <String>{for (final j in all) ...((j['trades'] as List?) ?? const []).cast<String>()};
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6).toDouble();
    Widget chip(String key, String label, bool selected, VoidCallback onTap) => Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: ChoiceChip(
              key: ValueKey(key),
              selected: selected,
              onSelected: (_) => onTap(),
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              label: Text(label, maxLines: 1)),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        child: TextField(
          key: const ValueKey('bookingSearch'),
          controller: _search,
          textInputAction: TextInputAction.search,
          onChanged: (v) => setState(() => _q = v),
          decoration: InputDecoration(
            isDense: true,
            hintText: l.imp1SearchBookings,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _q.isEmpty
                ? null
                : IconButton(
                    tooltip: l.imp1ClearFilters,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(() {
                          _search.clear();
                          _q = '';
                        })),
          ),
        ),
      ),
      SizedBox(
        height: 44 * scale,
        // not lazy: every chip exists for screen readers and tests
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), child: Row(children: [
          chip('fAction', l.imp1FilterAction, _status == 'action', () => setState(() => _status = _status == 'action' ? null : 'action')),
          chip('fPaid', l.statusPaid, _status == 'paid', () => setState(() => _status = _status == 'paid' ? null : 'paid')),
          chip('fCancelled', l.statusCancelled, _status == 'cancelled', () => setState(() => _status = _status == 'cancelled' ? null : 'cancelled')),
          chip('fDisputed', l.statusDisputed, _status == 'disputed', () => setState(() => _status = _status == 'disputed' ? null : 'disputed')),
          for (final t in tradesIn.take(8)) chip('fTrade$t', tradeLabel(l, t), _trade == t, () => setState(() => _trade = _trade == t ? null : t)),
        ])),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final jobs = widget.jobs;
    String tabLabel(String text, BookingGroup g) {
      final n = jobs?.where((j) => bookingGroup(j) == g && _matches(l, j)).length ?? 0;
      return n > 0 ? '$text ($n)' : text;
    }

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l.bookingsTitle),
          bottom: TabBar(
            labelColor: BC.brandDark,
            unselectedLabelColor: BC.inkSoft,
            indicatorColor: BC.brand,
            labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            tabs: [
              Tab(text: tabLabel(l.bookingsOpen, BookingGroup.open)),
              Tab(text: tabLabel(l.bookingsOngoing, BookingGroup.ongoing)),
              Tab(text: tabLabel(l.bookingsPast, BookingGroup.past)),
            ],
          ),
        ),
        body: Column(children: [
          if (jobs != null && jobs.isNotEmpty) _filters(l, jobs),
          if (jobs != null) UpdatedAgo(at: widget.updatedAt, padding: const EdgeInsets.fromLTRB(16, 2, 16, 0)),
          Expanded(
            child: TabBarView(children: [
              _list(context, l, jobs, BookingGroup.open, l.bookingsEmptyOpen),
              _list(context, l, jobs, BookingGroup.ongoing, l.bookingsEmptyOngoing),
              _list(context, l, jobs, BookingGroup.past, l.bookingsEmptyPast),
            ]),
          ),
        ]),
      ),
    );
  }
}


/// Home: "Your workers" - people this customer rated 4 or more, each with a one-tap "Hire again".
class YourWorkersRow extends StatefulWidget {
  const YourWorkersRow({super.key, required this.state, required this.jobs, required this.onHireAgain});
  final AppState state;
  final List<Json>? jobs;
  final ValueChanged<String> onHireAgain;
  @override
  State<YourWorkersRow> createState() => _YourWorkersRowState();
}

class _YourWorkersRowState extends State<YourWorkersRow> {
  List<Json> _workers = const [];
  String _sig = '';

  /// Changes when a job gets rated / completed (the list of favourites can change), not on every 4 s refresh.
  String get _signature =>
      '${widget.state.user?.id}:${(widget.jobs ?? const <Json>[]).where((j) => j['status'] == 'completed' && j['needs_rating'] != true).length}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(YourWorkersRow old) {
    super.didUpdateWidget(old);
    if (_signature != _sig) _load();
  }

  Future<void> _load() async {
    _sig = _signature;
    try {
      final w = await widget.state.api.favourites();
      if (mounted) setState(() => _workers = w);
    } catch (_) {/* the row is a bonus: hidden when it cannot load */}
  }

  @override
  Widget build(BuildContext context) {
    if (_workers.isEmpty) return const SizedBox.shrink();
    final l = L.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 20),
      SectionHeader(l.yourWorkers, padding: const EdgeInsets.fromLTRB(2, 0, 2, 8)),
      SizedBox(
        height: 226 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6), // room for large system fonts
        child: ListView.separated(
          key: const ValueKey('yourWorkers'),
          scrollDirection: Axis.horizontal,
          itemCount: _workers.length.clamp(0, 10),
          separatorBuilder: (_, __) => const SizedBox(width: 12),
          itemBuilder: (ctx, i) {
            final w = _workers[i];
            return SizedBox(
              width: 156,
              child: AppCard(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  CircleAvatar(radius: 24, backgroundColor: BC.brand, child: Text(initials(w['name'] as String), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
                  const SizedBox(height: 8),
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Flexible(child: Text(w['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: ctx.tt.titleSmall)),
                    if (w['police_verified'] == true) const Padding(padding: EdgeInsets.only(left: 4), child: PoliceBadge(size: 16)),
                  ]),
                  const SizedBox(height: 2),
                  Text((w['trades'] as List).map((t) => tradeLabel(l, t as String)).join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: BC.caption),
                  const SizedBox(height: 4),
                  StarBadge(w['rating'] as num),
                  if (AvailabilityChip.has(w['availability'])) ...[
                    const SizedBox(height: 4),
                    FittedBox(fit: BoxFit.scaleDown, child: AvailabilityChip(availability: w['availability'])),
                  ],
                  const Spacer(),
                  SecondaryButton(compact: true, icon: Icons.replay_circle_filled_rounded, label: l.hireAgain, onPressed: () => widget.onHireAgain(w['id'] as String)),
                ]),
              ),
            );
          },
        ),
      ),
    ]);
  }
}
