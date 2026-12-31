import 'dart:async';

import 'package:flutter/material.dart';

import '../common/notifications.dart';
import '../../core/ai_summary.dart';
import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/feed_logic.dart';
import '../../core/imp2_logic.dart';
import '../../core/location.dart';
import '../../core/outbox.dart';
import '../../core/poller.dart';
import '../../core/speech.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/design_widgets.dart';
import '../../widgets/imp1_widgets.dart' show JobChangedNote;
import '../../widgets/feat1_widgets.dart';
import '../../widgets/imp2_widgets.dart';
import '../../widgets/media.dart';
import '../../widgets/money_widgets.dart';
import '../../widgets/pay3_widgets.dart';
import '../../widgets/posted_time.dart';
import '../../widgets/refix_widgets.dart';
import '../../widgets/schedule.dart';
import '../../widgets/team_widgets.dart';
import '../../widgets/trust_widgets.dart';
import '../common/chat.dart';
import '../common/profile.dart';
import '../common/update_ui.dart';
import '../../widgets/wk5_widgets.dart';
import 'assignment_screen.dart';
import 'balance_flow.dart';
import 'growth_ui.dart';
import 'job_detail.dart';
import 'kyc_screens.dart';
import 'quick_quote.dart';
import 'refix_flow.dart';

/// Worker home — exactly four tabs, no hamburger, no nesting (design rule #2).
/// Every screen answers: "what do I do next to earn money?"
class WorkerShell extends StatefulWidget {
  const WorkerShell({super.key, required this.state});
  final AppState state;
  @override
  State<WorkerShell> createState() => _WorkerShellState();
}

/// Fired by the shell's poll / app resume: every visible tab reloads quietly (old data stays on screen).
class _RefreshTick extends ChangeNotifier {
  void fire() => notifyListeners();
}

class _WorkerShellState extends State<WorkerShell> with WidgetsBindingObserver {
  int _tab = 0;
  int _payCount = 0; // finished homeowner jobs waiting for "Paisa mila / Nahi mila" (badge on the Jobs tab)
  final _tick = _RefreshTick();
  late final Poller _poller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Outbox.instance.init(widget.state.api);
    // 4 s while the app is in the foreground (paused in the background, immediate refresh on resume).
    _poller = Poller(const Duration(seconds: 4), () async {
      _tick.fire();
      await _checkNotices();
    })
      ..start();
  }

  /// Same-day pay: "Rs 1,300 sent to your UPI ra****@okaxis" appears once, wherever the worker is in the app.
  Future<void> _checkNotices() async {
    try {
      final ns = await widget.state.api.workerNotices();
      if (ns.isEmpty || !mounted) return;
      final l = L.of(context);
      final m = ScaffoldMessenger.of(context);
      for (final n in ns) {
        if (n['kind'] != 'payout_sent') continue;
        m.showSnackBar(SnackBar(
          backgroundColor: BC.money,
          duration: const Duration(seconds: 6),
          content: Row(children: [
            const Icon(Icons.bolt_rounded, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(child: Text(l.payoutNotice(inr(n['amount_inr'] as num), '${n['upi']}'), maxLines: 3, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white, fontWeight: FontWeight.w600))),
          ]),
        ));
      }
      await widget.state.api.ackNotices([for (final n in ns) n['id'] as String]);
    } catch (_) {/* best effort: shown again on the next tick */}
  }

  @override
  void dispose() {
    _poller.dispose();
    _tick.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) Outbox.instance.flush();
    if (s != AppLifecycleState.resumed) AudioFocus.instance.stopAll();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return UpdateAware(
      state: widget.state,
      child: Scaffold(
        body: SafeArea(
          child: IndexedStack(index: _tab, children: [
            JobsTab(
              state: widget.state,
              refresh: _tick,
              onOpenEarnings: () => setState(() => _tab = 2),
              onPayCount: (n) {
                if (mounted && n != _payCount) setState(() => _payCount = n);
              },
            ),
            BidsTab(state: widget.state, active: _tab == 1, refresh: _tick),
            EarningsTab(state: widget.state, active: _tab == 2, refresh: _tick),
            WorkerProfileTab(state: widget.state, active: _tab == 3),
          ]),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) {
            AudioFocus.instance.stopAll();
            setState(() => _tab = i);
          },
          destinations: [
            NavigationDestination(
              icon: Badge(
                  key: const ValueKey('jobsPayBadge'), isLabelVisible: _payCount > 0, backgroundColor: BC.danger, label: Text('$_payCount'),
                  child: const Icon(Icons.handyman_outlined)),
              selectedIcon: Badge(key: const ValueKey('jobsPayBadgeSel'), isLabelVisible: _payCount > 0, backgroundColor: BC.danger, label: Text('$_payCount'), child: const Icon(Icons.handyman)),
              label: l.tabJobs,
              tooltip: _payCount > 0 ? '${l.tabJobs} · ${l.wk5PayBadge('$_payCount')}' : null,
            ),
            NavigationDestination(icon: const Icon(Icons.receipt_long_outlined), selectedIcon: const Icon(Icons.receipt_long), label: l.tabBids),
            NavigationDestination(icon: const Icon(Icons.currency_rupee_rounded), label: l.tabEarnings),
            NavigationDestination(icon: const Icon(Icons.person_outline_rounded), selectedIcon: const Icon(Icons.person_rounded), label: l.tabProfile),
          ],
        ),
      ),
    );
  }
}

/// Small chip that appears whenever something is waiting for network.
class PendingChip extends StatelessWidget {
  const PendingChip({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Outbox.instance,
        builder: (ctx, _) => Outbox.instance.pending == 0
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: StatusPill(label: L.of(context).pendingSync(Outbox.instance.pending), color: BC.pendingInk,
                      bg: BC.pendingSoft, icon: Icons.cloud_upload_outlined),
                ),
              ),
      );
}

// ================================================================== S4 Jobs
DateTime? _lastLocationPush; // the 4 s refresh must not re-send the phone's position every time

Future<(List<Json>, List<Json>, List<Json>)> _loadJobsData(AppState state) async {
  // "Near you" must mean near the worker's real position, not a saved home address.
  final stale = _lastLocationPush == null || DateTime.now().difference(_lastLocationPush!) > const Duration(minutes: 1);
  final p = stale ? await LocationService.quiet() : null;
  if (p != null) {
    _lastLocationPush = DateTime.now();
    try {
      await state.api.updateMyLocation(p.latitude, p.longitude);
    } catch (_) {}
  }
  final saved = state.api.savedJobs().catchError((Object _) => <Json>[]); // the bookmarks are a bonus: never block the feed on them
  return (await state.api.workerFeed(), await state.api.assignments(), await saved);
}

/// The month's visit bonus for the home banner (earnings `visit_bonus`). Fetched at most once a minute (the home reloads
/// every 4 s), right away after a "Paisa mila", and again when another account signs in.
Json? _bonusCache;
DateTime? _bonusAt;
String? _bonusUser;

Future<Json?> _homeBonus(AppState state, {bool force = false}) async {
  final uid = state.user?.id;
  final fresh = _bonusAt != null && DateTime.now().difference(_bonusAt!) < const Duration(minutes: 1);
  if (!force && fresh && uid == _bonusUser && _bonusCache != null) return _bonusCache;
  try {
    final e = await state.api.earnings();
    _bonusCache = (e['visit_bonus'] as Map?)?.cast<String, dynamic>();
    _bonusAt = DateTime.now();
    _bonusUser = uid;
  } catch (_) {
    if (uid != _bonusUser) _bonusCache = null; // never show another account's bonus
  }
  return _bonusCache;
}

/// Splits the worker's data into: ONE big active job, and everything else that needs action ("to do").
class _Split {
  _Split(List<Json> feed, List<Json> work, [List<Json> savedJobs = const []]) {
    saved = savedJobs;
    direct = feed.where((j) => j['direct'] != null).toList();
    jobs = feed.where((j) => j['direct'] == null).toList();
    bool isRefix(Json a) => a['kind'] == 'refix';
    final live = work.where((a) => const ['assigned', 'in_progress', 'disputed'].contains((a['job'] as Json)['status'])).toList();
    // Most urgent first: working now > paid & waiting > unpaid > dispute.
    int rank(Json a) {
      final st = (a['job'] as Json)['status'];
      final unpaid = (a['payment'] as Map?)?['escrow_state'] == 'created';
      if (st == 'in_progress') return 0;
      if (st == 'assigned' && !unpaid) return 1;
      if (st == 'assigned') return 2;
      return 3;
    }

    final mainJobs = live.where((a) => !isRefix(a)).toList()..sort((x, y) => rank(x).compareTo(rank(y)));
    refix = live.where(isRefix).toList();
    active = mainJobs.isEmpty ? null : mainJobs.first;
    others = mainJobs.skip(1).toList();
    // "Paisa mila?" comes first: a job waiting for the worker's payment answer is not a rating to-do yet (the rating is
    // asked right after "Paisa mila").
    payDue = sortBalanceConfirms(work.where(awaitingBalanceConfirm));
    final payIds = {for (final a in payDue) a['id']};
    toRate = work
        .where((a) => !isRefix(a) && (a['job'] as Json)['status'] == 'completed' && (a['ratings'] as Map)['worker_to_customer'] == null &&
            !payIds.contains(a['id']))
        .toList();
  }
  late final List<Json> direct, jobs, refix, others, toRate, saved, payDue;

  /// Re-fix visits for the home cards: a request waiting for his time first, then the soonest agreed time.
  List<Json> get refixSorted {
    int rank(Json a) => switch (((a['refix'] as Map?) ?? const {})['phase']) {
          'waiting_worker' => 0,
          'on_the_way' || 'working' => 1,
          'scheduled' => 2,
          'waiting_customer' => 3,
          _ => 4,
        };
    String at(Json a) => '${((a['refix'] as Map?) ?? const {})['slot_start'] ?? ''}';
    return [...refix]..sort((x, y) {
        final c = rank(x).compareTo(rank(y));
        return c != 0 ? c : at(x).compareTo(at(y));
      });
  }
  late final Json? active;
  int get todoCount => direct.length + refix.length + others.length + toRate.length + saved.length;
}

class JobsTab extends StatefulWidget {
  const JobsTab({super.key, required this.state, this.refresh, this.onOpenEarnings, this.onPayCount});
  final AppState state;
  final Listenable? refresh;

  /// The bonus banner opens the Earnings tab (the shell switches tabs); without it a bonus page is pushed.
  final VoidCallback? onOpenEarnings;

  /// How many "Paisa mila?" cards are showing (the shell's badge). Called after the frame, only when it changes.
  final ValueChanged<int>? onPayCount;
  @override
  State<JobsTab> createState() => _JobsTabState();
}

class _JobsTabState extends State<JobsTab> {
  AppState get state => widget.state;
  FeedFilters _filters = const FeedFilters();
  List<String> _myTrades = const []; // the trade chip only shows for a worker with two or more skills
  bool _profileLoaded = false;
  bool? _online; // "Online" / "Offline" under the greeting (null until the profile has loaded)
  Json? _bonus; // the month's visit bonus (big green banner), loaded with the feed
  String? _busyAid; // "Paisa mila" being sent for this hire
  int _lastPay = -1;

  Future<(List<Json>, List<Json>, List<Json>)> _load() async {
    final r = await _loadJobsData(state);
    final b = await _homeBonus(state);
    _bonus = b;
    return r;
  }

  Future<void> _paisaMila(Json a, Future<void> Function() reload) async {
    if (_busyAid != null) return;
    setState(() => _busyAid = a['id'] as String);
    try {
      final ok = await runPaisaMila(context, state, a);
      if (ok) _bonus = await _homeBonus(state, force: true);
    } finally {
      if (mounted) setState(() => _busyAid = null);
    }
    await reload();
  }

  /// Re-fix request on the home card: choose a time / can't do it (one action at a time).
  Future<void> _refixAct(Json a, Future<void> Function() reload, {required bool decline}) async {
    if (_busyAid != null) return;
    tapFeedback();
    setState(() => _busyAid = a['id'] as String);
    var sent = false;
    try {
      sent = decline ? await declineRefixRequest(context, state, a) : await chooseRefixTime(context, state, a);
    } finally {
      if (mounted) setState(() => _busyAid = null);
    }
    if (sent) await reload();
  }

  Future<void> _nahiMila(Json a, Future<void> Function() reload) async {
    if (_busyAid != null) return;
    if (await runNahiMila(context, state, a['id'] as String)) await reload();
  }

  Future<void> _openBonus() async {
    tapFeedback();
    if (widget.onOpenEarnings != null) {
      widget.onOpenEarnings!();
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BonusDetailsScreen(state: state)));
  }

  void _reportPay(int n) {
    if (n == _lastPay) return;
    _lastPay = n;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onPayCount?.call(n);
    });
  }

  @override
  void initState() {
    super.initState();
    FeedFilters.load().then((f) {
      if (mounted) setState(() => _filters = _profileLoaded ? f.forTrades(_myTrades) : f);
    });
    SeenJobs.load().then((_) {
      if (mounted) setState(() {}); // the "NEW" badges now know what was already opened
    });
    state.api.workerProfile().then((p) {
      if (mounted) {
        setState(() {
          _myTrades = ((p['trades'] as List?) ?? const []).cast<String>();
          _profileLoaded = true;
          _online = p['is_online'] is bool ? p['is_online'] as bool : null;
        });
        // a saved trade chip this worker cannot see (another account on the phone, a removed skill) would hide every job
        final ok = _filters.forTrades(_myTrades);
        if (!identical(ok, _filters)) _setFilters(ok);
      }
    }).catchError((Object _) {});
  }

  void _setFilters(FeedFilters f) {
    setState(() => _filters = f);
    f.save();
  }

  /// "Near me" needs to know where he is: asks for the location (the same permission flow as the blue banner), sends it
  /// and reloads the feed. True when the distances are known now.
  Future<bool> _askLocation(Future<void> Function() reload) async {
    final p = await LocationService.get(context, precise: false);
    if (p == null) return false;
    try {
      await state.api.updateMyLocation(p.latitude, p.longitude);
    } catch (_) {
      return false;
    }
    await reload();
    return true;
  }

  Future<void> _openJob(Json j, Future<void> Function() reload) async {
    tapFeedback();
    final id = j['id'] as String;
    unawaited(SeenJobs.mark(id)); // in memory at once, saved in the background
    setState(() {}); // the NEW badge goes as soon as the job is opened
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => JobDetailScreen(state: state, jobId: id)));
    await reload();
  }

  /// The first voice note of a job, from the job detail (signed URL, only when the media policy allows it).
  Future<String?> _voiceUrl(String id) async {
    try {
      final d = await state.api.workerJob(id);
      for (final it in ((d['work_items'] as List?) ?? const []).whereType<Map>()) {
        final a = it['audio'];
        if (a is Map && a['url'] is String && (a['url'] as String).isNotEmpty) return a['url'] as String;
      }
    } catch (_) {/* offline: the button shows retry */}
    return null;
  }

  /// Orange "Send price" on a card: the quick sheet for a single-card homeowner job, the full job screen otherwise.
  Future<void> _quickQuote(Json j, Future<void> Function() reload) async {
    if (needsFullDetail(j)) return _openJob(j, reload);
    tapFeedback();
    unawaited(SeenJobs.mark(j['id'] as String));
    setState(() {});
    final r = await showQuickQuoteSheet(context, state, j);
    if (!mounted) return;
    if (r == QuickQuoteResult.openFull) return _openJob(j, reload);
    await reload();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final lang = state.language ?? 'hi';
    return AsyncList<(List<Json>, List<Json>, List<Json>)>(
      refresh: widget.refresh,
      load: _load,
      builder: (ctx, data, reload) {
        final (feed, work, saved) = data;
        final sp = _Split(feed, work, saved);
        // the chips' order alone (newest first by default). Quoted jobs keep their place with "Price sent ₹X"; opening a
        // job or a 4 s refresh never moves a card.
        final jobs = _filters.apply(sp.jobs);
        final distanceKnown = FeedFilters.distanceKnown(sp.jobs);
        final fresh = jobs.where((j) => isNewJob(j)).length;
        _reportPay(sp.payDue.length);

        Future<void> openTodo() async {
          await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => WorkerTodoScreen(state: state)));
          await reload();
        }

        final name = (state.user?.name ?? '').trim().split(RegExp(r'\s+')).first;
        final jobsLine = l.dsJobsForYou(jobs.length);
        return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          // top bar: "Namaste, Ramesh" + online status, read-aloud, notifications, messages
          _HomeTopBar(
            state: state,
            title: name.isEmpty ? l.jobsNear : l.hello(name),
            online: _online,
            sub: jobsLine,
            speech: '${name.isEmpty ? l.jobsNear : l.hello(name)}. $jobsLine${fresh > 0 ? '. ${l.feedNewCount(fresh)}' : ''}',
            lang: lang,
          ),
          const SizedBox(height: 4),
          const PendingChip(),
          // 0) "Paisa mila?" for every finished homeowner job - above everything else, answerable right here
          for (final a in sp.payDue) ...[
            BalanceConfirmCard(
              a: a,
              busy: _busyAid == a['id'],
              onPaid: () => _paisaMila(a, reload),
              onNotPaid: () => _nahiMila(a, reload),
            ),
            const SizedBox(height: 12),
          ],
          // 0a) warranty re-fix: a new request asks "Choose a time" / "Can't do it" right here; afterwards the card says
          // what happens next (waiting for the customer / scheduled for ... / support has it). Requests first.
          for (final a in sp.refixSorted) ...[
            RefixWorkerCard(
              a: a,
              lang: lang,
              busy: _busyAid == a['id'],
              onChoose: () => _refixAct(a, reload, decline: false),
              onDecline: () => _refixAct(a, reload, decline: true),
              onOpen: () async {
                tapFeedback();
                await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AssignmentScreen(state: state, assignmentId: a['id'] as String)));
                await reload();
              },
            ),
            const SizedBox(height: 12),
          ],
          // 0b) one row: the month's bonus (green, tap = Earnings with the big card) + "To do 4" (amber, tap = the list)
          HomeSummaryStrip(
            bonus: _bonus,
            onBonus: _openBonus,
            todoCount: sp.todoCount,
            todoDetail: _todoParts(l, sp).join(' · '),
            onTodo: openTodo,
          ),
          const SizedBox(height: 12),
          if (LocationService.last == null) ...[
            InfoBanner(
              icon: Icons.location_searching_rounded,
              color: BC.info,
              text: l.turnOnLocationForJobs,
              action: l.turnOn,
              onTap: () => _askLocation(reload),
            ),
            const SizedBox(height: 12),
          ],
          // 1) at most ONE big active job
          if (sp.active != null) ...[
            ActiveWorkCard(
              a: sp.active!,
              lang: lang,
              onTap: () async {
                tapFeedback();
                await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AssignmentScreen(state: state, assignmentId: sp.active!['id'] as String)));
                await reload();
              },
            ),
            const SizedBox(height: 12),
          ],
          if (state.user != null && state.user!.kycLevel < 1 && work.isNotEmpty) ...[
            KycNudge(state: state, onDone: reload),
            const SizedBox(height: 12),
          ],
          // 2) new jobs: section title + "4 new jobs" pill, then the compact chip row
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 4, 0, 0),
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(l.jobsNear, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w700)),
              if (fresh > 0)
                Container(
                  key: const ValueKey('newJobsCount'),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: BC.info, borderRadius: BorderRadius.circular(999)),
                  child: Text(l.feedNewCount(fresh), maxLines: 1,
                      style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800, height: 1.3)),
                ),
            ]),
          ),
          FeedFilterBar(
            filters: _filters,
            onChanged: _setFilters,
            trades: _myTrades,
            lang: lang,
            compact: true,
            needsLocation: !distanceKnown,
            onNeedLocation: () => _askLocation(reload),
          ),
          const SizedBox(height: 4),
          if (jobs.isEmpty && sp.jobs.isNotEmpty && _filters.active)
            // The chips hid everything: say so and offer the way out.
            EmptyState(
              icon: Icons.filter_alt_off_rounded,
              title: l.i2NoMatchTitle,
              text: l.i2NoMatchBody,
              actions: [PrimaryButton(key: const ValueKey('clearFilters'), icon: Icons.filter_alt_off_rounded, label: l.i2ClearFilters, onPressed: () => _setFilters(_filters.cleared()))],
            )
          else if (jobs.isEmpty)
            FeedEmptyState(
              onCheckAgain: reload,
              onClearFilters: _filters.active ? () => _setFilters(_filters.cleared()) : null,
            )
          else
            for (final (i, j) in jobs.indexed) ...[
              // newest first: a thin "Just now" / "Earlier today" / "Yesterday" / "Older" label where the list crosses a bucket
              if (_filters.sort == FeedSort.newest && _bucketStarts(jobs, i) != null)
                FeedBucketHeader(key: ValueKey('feedBucket-${_bucketStarts(jobs, i)!.name}'), bucket: _bucketStarts(jobs, i)!),
              JobCard(
                key: ValueKey('job-${j['id']}'),
                job: j,
                lang: lang,
                isNew: isNewJob(j),
                onTap: () => _openJob(j, reload),
                onQuote: () => _quickQuote(j, reload),
                voiceUrl: j['audio'] == null ? null : () => _voiceUrl(j['id'] as String),
                saved: j['saved'] == true,
                onSave: () async {
                  await toggleSaveJob(context, state, j['id'] as String, saved: j['saved'] == true);
                  await reload();
                },
                onHide: () async {
                  if (await hideJobWithUndo(context, state, j['id'] as String)) await reload();
                },
              ),
              const SizedBox(height: 12),
            ],
        ]);
      },
    );
  }
}

/// The time bucket that starts at [jobs][i] (null when it is the same as the card above). Uses the current time.
FeedBucket? _bucketStarts(List<Json> jobs, int i) {
  final p = FeedFilters.postedAt(jobs[i]);
  if (p == null) return null;
  final b = feedBucket(p);
  if (i == 0) return b;
  final prev = FeedFilters.postedAt(jobs[i - 1]);
  return prev != null && feedBucket(prev) == b ? null : b;
}

/// "⭐ 4 to rate", "🔧 1 re-fix"...: what the To-do tile holds (read aloud / by screen readers).
List<String> _todoParts(L l, _Split sp) => [
      if (sp.direct.isNotEmpty) '❤ ${l.wkTodoDirect(sp.direct.length)}',
      if (sp.toRate.isNotEmpty) '⭐ ${l.wkTodoRate(sp.toRate.length)}',
      if (sp.refix.isNotEmpty) '🔧 ${l.wkTodoRefix(sp.refix.length)}',
      if (sp.others.isNotEmpty) '+${l.wkTodoMore(sp.others.length)}',
      if (sp.saved.isNotEmpty) '🔖 ${l.i2TodoSaved(sp.saved.length)}',
    ];

/// Worker home top bar: "Namaste, Ramesh" (bold 20) over "● Online · 5 jobs for you", then the read-aloud, notification
/// (unread badge) and messages buttons, each a 48 dp target.
class _HomeTopBar extends StatelessWidget {
  const _HomeTopBar({required this.state, required this.title, required this.sub, required this.speech, required this.lang, this.online});
  final AppState state;
  final String title, sub, speech, lang;
  final bool? online;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final big = bigText(context, 1.25);
    return Row(key: const ValueKey('homeTopBar'), children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, key: const ValueKey('homeGreeting'), maxLines: big ? 2 : 1, overflow: TextOverflow.ellipsis,
              style: context.tt.headlineSmall!.copyWith(fontSize: 20, fontWeight: FontWeight.w800, height: 1.25)),
          Row(children: [
            if (online != null) ...[
              Icon(Icons.circle, size: 10, color: online! ? BC.money : kInkMuted),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(online == null ? sub : '${online! ? l.dsOnline : l.dsOffline} · $sub', maxLines: big ? 2 : 1, overflow: TextOverflow.ellipsis,
                  style: BC.caption.copyWith(color: kInkMuted, fontSize: 13)),
            ),
          ]),
        ]),
      ),
      const SizedBox(width: 4),
      ReadButton(text: speech, lang: lang, size: 36),
      NotificationBell(state: state),
      ChatInboxButton(state: state),
    ]);
  }
}

/// Opened from the To-do strip: direct requests, customers to rate, re-fix visits, other active jobs.
class WorkerTodoScreen extends StatelessWidget {
  const WorkerTodoScreen({super.key, required this.state});
  final AppState state;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final lang = state.language ?? 'hi';
    final myName = state.user?.name?.split(' ').first ?? '';
    return Scaffold(
      appBar: AppBar(title: Text(l.wkTodoTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: AsyncList<(List<Json>, List<Json>, List<Json>)>(
        load: () => _loadJobsData(state),
        builder: (ctx, data, reload) {
          final sp = _Split(data.$1, data.$2, data.$3);
          Future<void> openA(Json a) async {
            tapFeedback();
            await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AssignmentScreen(state: state, assignmentId: a['id'] as String)));
            await reload();
          }

          Widget group(String title, List<Widget> items) => items.isEmpty
              ? const SizedBox.shrink()
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SectionHeader(title, padding: const EdgeInsets.fromLTRB(2, 12, 2, 8)),
                  ...items,
                ]);
          if (sp.todoCount == 0) return ListView(padding: const EdgeInsets.all(16), children: [EmptyState(icon: Icons.check_circle_outline_rounded, text: l.wkTodoEmpty)]);
          return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
            group(l.directBadge, [
              for (final j in sp.direct)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: JobCard(
                    job: j,
                    lang: lang,
                    workerName: myName,
                    onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => JobDetailScreen(state: state, jobId: j['id'] as String)));
                      await reload();
                    },
                    onDecline: () async {
                      try {
                        await state.api.declineDirect(j['id'] as String);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(backgroundColor: BC.ink, content: Text(l.directDeclinedDone, style: const TextStyle(fontSize: 15, color: Colors.white))));
                        }
                        await reload();
                      } catch (e) {
                        if (context.mounted) showError(context, e);
                      }
                    },
                  ),
                ),
            ]),
            group(l.rateCustomerCta, [
              for (final a in sp.toRate) Padding(padding: const EdgeInsets.only(bottom: 10), child: ActiveWorkCard(a: a, lang: lang, compact: true, onTap: () => openA(a))),
            ]),
            group(l.refixBadge, [
              for (final a in sp.refix) Padding(padding: const EdgeInsets.only(bottom: 10), child: ActiveWorkCard(a: a, lang: lang, compact: true, onTap: () => openA(a))),
            ]),
            group(l.todaysWork, [
              for (final a in sp.others) Padding(padding: const EdgeInsets.only(bottom: 10), child: ActiveWorkCard(a: a, lang: lang, compact: true, onTap: () => openA(a))),
            ]),
            group(l.i2SavedTitle, [
              for (final j in sp.saved)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: JobCard(
                    key: ValueKey('saved-${j['id']}'),
                    job: j,
                    lang: lang,
                    onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => JobDetailScreen(state: state, jobId: j['id'] as String)));
                      await reload();
                    },
                    saved: true,
                    onSave: () async {
                      await toggleSaveJob(context, state, j['id'] as String, saved: true);
                      await reload();
                    },
                    onHide: () async {
                      if (await hideJobWithUndo(context, state, j['id'] as String)) await reload();
                    },
                  ),
                ),
            ]),
          ]);
        },
      ),
    );
  }
}

/// Status card for work the worker already won: one glance, one tap. [compact] is the list variant.
class ActiveWorkCard extends StatelessWidget {
  const ActiveWorkCard({super.key, required this.a, required this.onTap, this.lang = 'hi', this.compact = false});
  final Json a;
  final VoidCallback onTap;
  final String lang;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final job = a['job'] as Json;
    final status = job['status'] as String;
    final unpaid = (a['payment'] as Map?)?['escrow_state'] == 'created';
    final rfPhase = ((a['refix'] as Map?) ?? const {})['phase'];
    final (label, icon) = switch (status) {
      'assigned' when rfPhase == 'waiting_worker' => (l.rfChooseTime, Icons.event_available_rounded),
      'assigned' when rfPhase == 'waiting_customer' => (l.rfWaitCustomer(((a['customer_name'] as String?) ?? '').split(' ').first), Icons.hourglass_top_rounded),
      'assigned' when rfPhase == 'support' => (l.rfWorkerSupport, Icons.support_agent_rounded),
      'assigned' when rfPhase == 'scheduled' => (l.rfWorkerScheduledTitle(refixWhen(l, a['refix'] as Map?)), Icons.event_rounded),
      'assigned' when unpaid => (l.waitingForPayment, Icons.hourglass_top_rounded),
      'assigned' => (l.workAssigned, Icons.event_available_rounded),
      'in_progress' when a['rework_open'] == true => (l.reworkCardTitle, Icons.replay_rounded),
      'in_progress' when a['worker_done_at'] != null => (l.waitingCustomerConfirm, Icons.hourglass_bottom_rounded),
      'in_progress' => (l.workInProgress, Icons.construction_rounded),
      'disputed' => (l.statusDisputed, Icons.gavel_rounded),
      _ => (l.rateCustomerCta, Icons.star_rounded),
    };
    final sub = '${job['locality']} · ${a['kind'] == 'refix' ? l.refixBadge : inr(a['price_inr'] as num)}';
    final big = !compact;
    return AppCard(
      color: BC.money,
      borderColor: BC.money,
      radius: BC.rMd,
      padding: EdgeInsets.all(big ? BC.padLg : BC.pad),
      shadow: big,
      onTap: onTap,
      child: Row(children: [
        Container(
          width: big ? 56 : 44,
          height: big ? 56 : 44,
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(16)),
          child: Icon(icon, color: Colors.white, size: big ? 30 : 24),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (big) Text(l.todaysWork, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.labelMedium!.copyWith(color: Colors.white70)),
            Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleLarge!.copyWith(color: Colors.white, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: context.tt.titleSmall!.copyWith(color: Colors.white.withValues(alpha: 0.92), fontWeight: FontWeight.w500, fontFeatures: BC.tabular)),
          ]),
        ),
        const SizedBox(width: 4),
        Column(mainAxisSize: MainAxisSize.min, children: [
          if (big) ReadButton(text: '$label. $sub', lang: lang, size: 40) else const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 28),
        ]),
      ]),
    );
  }
}

/// Feed card v4 (fx7, owner: "show how long ago it was posted at the top, newest first, so he knows to apply").
/// Top row: the time chip ("⚡ Posted 5 min ago", orange under 15 min, grey when old) with the NEW / Urgent pills on the
/// right. Then a 56 dp photo (tap = all photos full screen) or the trade's coloured icon beside "Plumber · Mason", the AI
/// summary (bold, 2 lines), "📍 Kothrud · 1.2 km", "📅 Today, 9:30 AM · 2 tasks". Then the green bonus pill and the
/// orange "Send price" (or the "Price sent ₹X" pill on a muted card), the voice note (or read-aloud) and a ⋮ menu
/// (Save for later / Not interested). No fair / estimated price anywhere.
class JobCard extends StatelessWidget {
  const JobCard({
    super.key,
    required this.job,
    required this.onTap,
    this.workerName = '',
    this.onDecline,
    this.lang = 'hi',
    this.onSave,
    this.onHide,
    this.saved = false,
    this.isNew = false,
    this.onQuote,
    this.voiceUrl,
  });
  final Json job;

  /// "Save for later" / "Not interested" in the card's ⋮ menu (not shown on direct requests: those are declined instead).
  final VoidCallback? onSave, onHide;
  final bool saved;
  final String lang;

  /// Opens the full job screen.
  final VoidCallback onTap;

  /// The orange "Send price" button (the feed opens the quick sheet); null = it opens [onTap].
  final VoidCallback? onQuote;

  /// Posted in the last 24 h and not opened yet: bright "NEW" badge.
  final bool isNew;

  /// Finds the customer's voice note when its play button is first tapped (the feed carries no audio URL: the job
  /// detail hands out a signed one when the access policy allows). Null = the card offers read-aloud instead.
  final Future<String?> Function()? voiceUrl;

  /// Direct request ("hire again"): the worker's first name for the greeting, and a Decline action.
  final String workerName;
  final VoidCallback? onDecline;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final id = '${job['id']}';
    final thumbs = ((job['thumbnails'] as List?) ?? const []).cast<String>();
    final audio = job['audio'] as Map?;
    final trades = [for (final t in (job['trades'] as List?) ?? const []) t is Map ? '${t['code']}' : '$t'];
    final dist = job['distance_km'] as num?;
    final posted = DateTime.tryParse('${job['posted_at'] ?? ''}');
    final ago = posted == null ? '' : postedAgo(l, posted);
    final where = '${job['locality'] ?? ''}${dist != null ? ' · ${l.kmAway(dist.toStringAsFixed(1))}' : ''}';
    final direct = (job['direct'] as Map?)?.cast<String, dynamic>();
    final applied = job['already_bid'] == true;
    final urgent = job['urgent'] == true; // red border + pill; in recency order like every job ("Best for you" lifts it)
    final team = job['kind'] == 'team';
    final ai = job['ai'] is Map ? (job['ai'] as Map).cast<String, dynamic>() : null;
    final aiText = ai == null ? '' : AiSummary.textFor(ai, lang).trim();
    final count = (job['work_count'] as num?)?.toInt();
    final tradeNames = trades.toSet().map((t) => tradeLabel(l, t)).join(' · ');
    final title = aiText.isNotEmpty ? aiText : trades.toSet().map((t) => tradeLabel(l, t)).join(', ');
    final bonus = team ? 0 : ((job['visit_bonus_inr'] as num?) ?? maxBonusInr());
    final speech = l.feedJobSpeech(title, where, ago);
    final audioUrl = (audio?['url'] as String?) ?? '';
    final audioSecs = ((audio?['duration_sec'] ?? audio?['total_seconds']) as num?)?.toInt() ?? 0;
    final hasVoice = audio != null && (audioUrl.isNotEmpty || voiceUrl != null);
    final style = TradeStyle.of(trades.isEmpty ? '' : trades.first);
    final tradeInk = Color.lerp(style.color, BC.ink, 0.3)!; // trade colour, darkened so small text stays readable
    final whenText = scheduleText(l, job['scheduled_for'] as String?, job['time_slot'] as String?);
    final whenLine = [if (whenText != null) whenText, if (count != null && count > 1) l.workCount(count)].join(' · ');
    const meta = TextStyle(fontSize: 14, fontWeight: FontWeight.w500, height: 1.35, color: kInkMuted);

    final thumb = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 56,
        height: 56,
        child: thumbs.isEmpty
            ? Container(color: style.color.withValues(alpha: 0.12), alignment: Alignment.center, child: Icon(style.icon, size: 28, color: tradeInk))
            : AppImage(thumbs.first, width: 56, height: 56),
      ),
    );

    final action = ListenableBuilder(
      listenable: Outbox.instance,
      builder: (ctx, _) {
        if (Outbox.instance.hasPendingFor('bid', id)) {
          return StatusPill(label: l.bidSavedOffline, color: BC.pendingInk, bg: BC.pendingSoft, icon: Icons.cloud_upload_outlined);
        }
        if (applied) {
          return StatusPill(
              key: ValueKey('priceSent-$id'),
              label: l.feedPriceSent(inr(job['my_price_inr'] as num?)),
              color: BC.money,
              bg: BC.moneySoft,
              icon: Icons.check_circle_rounded);
        }
        return PrimaryButton(
          key: ValueKey('quickQuote-$id'),
          compact: true,
          onPressed: onQuote ?? onTap,
          icon: team ? Icons.group_add_rounded : Icons.currency_rupee_rounded,
          label: team ? l.teamSeeAndJoin : l.quotePrice,
        );
      },
    );

    // the customer's voice note (tap to play, never auto-plays); without one, the card is read aloud
    final Widget voice = hasVoice
        ? AudioPlayerCard(key: ValueKey('jobVoice-$id'), url: audioUrl, durationSec: audioSecs, compact: true, resolveUrl: voiceUrl)
        : ReadButton(text: speech, lang: lang, size: 40);

    final hasMenu = direct == null && (onSave != null || onHide != null);
    final Widget? menu = !hasMenu
        ? null
        : PopupMenuButton<String>(
            key: ValueKey('jobMore-$id'),
            tooltip: l.dsMoreOptions,
            icon: const Icon(Icons.more_vert_rounded, color: kInkMuted),
            onSelected: (v) {
              tapFeedback();
              if (v == 'save') onSave?.call();
              if (v == 'hide') onHide?.call();
            },
            itemBuilder: (c) => [
              if (onSave != null)
                PopupMenuItem<String>(
                  key: const ValueKey('markSave'),
                  value: 'save',
                  child: _MenuRow(icon: saved ? Icons.bookmark_remove_rounded : Icons.bookmark_add_outlined, label: saved ? l.i2RemoveSaved : l.i2SaveLater),
                ),
              if (onHide != null)
                PopupMenuItem<String>(
                  key: const ValueKey('markHide'),
                  value: 'hide',
                  child: _MenuRow(icon: Icons.visibility_off_outlined, label: l.i2NotInterested),
                ),
            ],
          );

    // homeowner (single) job: the visit bonus, before he even quotes. fx7: no fair / estimated price anywhere.
    final Widget? money = bonus > 0 ? Align(alignment: AlignmentDirectional.centerStart, child: BonusPill(amount: bonus, compact: true)) : null;

    final buttons = <Widget>[voice, if (menu != null) menu];

    return AppCard(
      key: ValueKey('jobCard-$id'),
      padding: const EdgeInsets.fromLTRB(12, 12, 6, 8),
      shadow: !applied,
      // applied jobs sit back (muted, no shadow) so the ones he still has to price stand out
      color: direct != null ? BC.brandSoft : (applied ? BC.bg : BC.card),
      borderColor: direct != null ? BC.brand : (urgent ? BC.danger : (isNew ? BC.info : BC.line)),
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (direct != null) ...[
          Align(alignment: AlignmentDirectional.centerStart, child: StatusPill(label: l.directBadge, color: Colors.white, bg: BC.brand, icon: Icons.favorite_rounded)),
          const SizedBox(height: 6),
          Text(l.directWantsYou(workerName, '${direct['customer_name'] ?? ''}'), maxLines: 3, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium),
          if (_directLeft(l, direct['until'] as String?).isNotEmpty) Text(_directLeft(l, direct['until'] as String?), style: BC.caption),
          const SizedBox(height: 8),
        ],
        // top row: when it was posted (the owner's "5 min ago" highlight) ........ [Saved] [NEW] [Urgent]
        Padding(
          key: ValueKey('jobTop-$id'),
          padding: const EdgeInsetsDirectional.only(end: 6, bottom: 8),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              if (posted != null) PostedChip(key: ValueKey('jobPosted-$id'), posted: posted),
              Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (saved && direct == null) Icon(Icons.bookmark_rounded, size: 20, color: BC.brandDark, semanticLabel: l.dsSaved),
                if (isNew) NewBadge(key: ValueKey('newBadge-$id')),
                if (urgent) const UrgentBadge(),
              ]),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (thumbs.isEmpty)
              ExcludeSemantics(child: thumb)
            else
              Semantics(
                button: true,
                label: l.i2OpenPhoto(1, thumbs.length),
                excludeSemantics: true,
                onTap: () => _openPhotos(context, thumbs),
                child: GestureDetector(key: ValueKey('jobThumb-$id'), onTap: () => _openPhotos(context, thumbs), child: thumb),
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // line 1: "🔧 Plumber · Mason"
                Row(children: [
                  Icon(style.icon, size: 16, color: tradeInk),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(tradeNames, key: ValueKey('jobTrades-$id'), maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, height: 1.35, color: tradeInk)),
                  ),
                ]),
                const SizedBox(height: 4),
                // line 2: the AI summary
                Text(title, key: ValueKey('jobTitle-$id'), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: context.tt.titleMedium!.copyWith(fontWeight: FontWeight.w700, height: 1.3)),
                const SizedBox(height: 4),
                // line 3: where and how far (the posted time moved to the top row)
                _MetaLine(icon: Icons.place_outlined, text: where, style: meta),
                // line 4: when the work is wanted (+ "2 tasks")
                if (whenLine.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  _MetaLine(icon: Icons.event_outlined, text: whenLine, style: meta),
                ],
              ]),
            ),
          ]),
        ),
        if (team) ...[
          const SizedBox(height: 8),
          TeamNeedsBanner(team: job['team'] as Map?, max: 2),
        ],
        // "Cash payment" (contractor pays wages himself) / "Pays digitally ✓" / "Insured job 🛡"
        if (MoneyTags.any(job)) ...[const SizedBox(height: 6), MoneyTags.of(job)],
        // the bonus pill ("🎁 + up to ₹20 bonus"), then the wide orange button with the voice note and the ⋮ menu beside it
        if (money != null) ...[const SizedBox(height: 8), Padding(padding: const EdgeInsetsDirectional.only(end: 6), child: money)],
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: Align(alignment: AlignmentDirectional.centerStart, child: action)),
          const SizedBox(width: 4),
          ...buttons,
        ]),
        if (direct != null && onDecline != null && job['already_bid'] != true) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: SecondaryButton(label: l.directDecline, icon: Icons.close_rounded, onPressed: onDecline),
          ),
        ],
      ]),
    );
  }

  static void _openPhotos(BuildContext context, List<String> photos) {
    tapFeedback();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
        body: SafeArea(child: Center(child: PhotoGallery(photos: photos, height: 420))),
      ),
    ));
  }
}

/// One meta line on a job card: a small icon and a single line of text that ends in "…" when it does not fit.
class _MetaLine extends StatelessWidget {
  const _MetaLine({required this.icon, required this.text, required this.style});
  final IconData icon;
  final String text;
  final TextStyle style;
  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(icon, size: 15, color: kInkMuted),
        const SizedBox(width: 4),
        Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
      ]);
}

/// A row in the job card's ⋮ menu: icon + label.
class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 22, color: BC.inkSoft),
        const SizedBox(width: 12),
        Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall)),
      ]);
}

/// Bright blue "NEW" badge: the first 3 minutes of every job, then until the worker opens it (24 h at most; `isNewJob`).
class NewBadge extends StatelessWidget {
  const NewBadge({super.key});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: BC.info, borderRadius: BorderRadius.circular(6)),
        child: Text(L.of(context).feedNewBadge, maxLines: 1,
            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w900, letterSpacing: 0.6, height: 1.2)),
      );
}

String _directLeft(L l, String? until) {
  final t = until == null ? null : DateTime.tryParse(until);
  if (t == null) return '';
  final left = t.difference(DateTime.now());
  if (left.isNegative) return '';
  return l.directUntil(l.directLeft(left.inHours, left.inMinutes % 60));
}

// ================================================================== S6 My Bids
class BidsTab extends StatelessWidget {
  const BidsTab({super.key, required this.state, required this.active, this.refresh});
  final Listenable? refresh;
  final AppState state;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    if (!active) return const SizedBox.shrink(); // load when opened (saves data)
    return AsyncList<List<Json>>(
      refresh: refresh,
      load: state.api.myBids,
      builder: (ctx, bids, reload) => ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 0, 12),
          child: Text(l.tabBids, style: context.tt.headlineSmall!.copyWith(fontSize: 22, fontWeight: FontWeight.w800)),
        ),
        const PendingChip(),
        if (bids.isEmpty) EmptyState(icon: Icons.receipt_long_rounded, text: l.noBidsYet, actions: [SecondaryButton(expand: false, icon: Icons.refresh_rounded, label: l.retry, onPressed: () => reload())]),
        for (final b in bids) ...[
          _BidRow(state: state, bid: b, onChanged: reload),
          const SizedBox(height: 12),
        ],
      ]),
    );
  }
}

class _BidRow extends StatefulWidget {
  const _BidRow({required this.state, required this.bid, required this.onChanged});
  final AppState state;
  final Json bid;
  final Future<void> Function() onChanged;
  @override
  State<_BidRow> createState() => _BidRowState();
}

class _BidRowState extends State<_BidRow> {
  bool _withdrawing = false;

  Future<void> _withdraw() async {
    if (_withdrawing) return;
    setState(() => _withdrawing = true);
    try {
      await widget.state.api.withdrawBid(widget.bid['id'] as String);
      await widget.onChanged();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _withdrawing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final bid = widget.bid;
    final job = bid['job'] as Json;
    final status = bid['status'] as String;
    // Colour alone tells the story: amber waiting, green won, grey not selected.
    final (label, fg, bg, icon) = switch (status) {
      'pending' => (l.bidPending, BC.pendingInk, BC.pendingSoft, Icons.hourglass_top_rounded),
      'accepted' => (l.bidAccepted, BC.money, BC.moneySoft, Icons.check_circle_rounded),
      'withdrawn' => (l.bidWithdrawn, BC.closed, BC.closedSoft, Icons.undo_rounded),
      _ => (l.bidNotSelected, BC.closed, BC.closedSoft, Icons.do_not_disturb_on_rounded),
    };
    final trades = ((job['trades'] as List?) ?? const []).toSet().map((t) => tradeLabel(l, '$t')).join(', ');
    final summary = [if (trades.isNotEmpty) trades, if ('${job['locality'] ?? ''}'.isNotEmpty) '${job['locality']}'].join(' · ');
    final sent = agoText(l, bid['created_at'] as String?);
    final whenText = scheduleText(l, job['scheduled_for'] as String?, job['time_slot'] as String?);
    final meta = [if (sent != null) sent, if (whenText != null) whenText].join(' · ');
    // design pass: price + status chip on the first line, the job in one line, then when; withdraw only while waiting
    return AppCard(
      key: ValueKey('bidRow-${bid['id']}'),
      padding: EdgeInsets.zero,
      onTap: () async {
        final aid = bid['assignment_id'] as String?;
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => aid != null ? AssignmentScreen(state: widget.state, assignmentId: aid) : JobDetailScreen(state: widget.state, jobId: job['id'] as String)));
        await widget.onChanged();
      },
      child: Container(
        decoration: BoxDecoration(border: Border(left: BorderSide(color: fg, width: 4))),
        padding: const EdgeInsets.fromLTRB(12, 12, 6, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(borderRadius: BorderRadius.circular(12), child: AppImage(job['thumbnail'] as String?, width: 48, height: 48)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(inr(bid['price_inr'] as num), maxLines: 1, style: context.tt.displaySmall!.copyWith(fontSize: 20, fontWeight: FontWeight.w800, height: 1.25)),
                  StatusPill(key: ValueKey('bidStatus-${bid['id']}'), label: label, color: fg, bg: bg, icon: icon),
                ]),
                const SizedBox(height: 4),
                Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall),
                if (meta.isNotEmpty) Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: BC.caption.copyWith(color: kInkMuted)),
              ]),
            ),
            ReadButton(text: '${inr(bid['price_inr'] as num)}. $summary. $label', lang: widget.state.language ?? 'hi'),
          ]),
          if (status == 'pending') ...[
            const SizedBox(height: 4),
            Wrap(
              alignment: bid['job_changed'] == true ? WrapAlignment.spaceBetween : WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                if (bid['job_changed'] == true) const JobChangedNote(compact: true),
                TextButton(
                  onPressed: _withdrawing ? null : _withdraw,
                  style: TextButton.styleFrom(foregroundColor: BC.danger, minimumSize: const Size(0, 48)),
                  child: Text(l.withdrawBid, maxLines: 2, textAlign: TextAlign.center),
                ),
              ],
            ),
          ],
          if (status == 'rejected')
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 6, 4),
              child: Text(l.bidNotSelectedMsg, style: BC.subtle),
            ),
        ]),
      ),
    );
  }
}

// ================================================================== S7 Earnings
class EarningsTab extends StatelessWidget {
  const EarningsTab({super.key, required this.state, required this.active, this.refresh});
  final Listenable? refresh;
  final AppState state;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final lang = state.language ?? 'hi';
    if (!active) return const SizedBox.shrink();
    return AsyncList<Json>(
      refresh: refresh,
      load: state.api.earnings,
      builder: (ctx, e, reload) {
        final kyc = e['kyc'] as Json;
        final available = e['available_inr'] as num;
        final history = (e['history'] as List).cast<Json>();
        return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
          // The month's visit bonus first: big, green, "on 1 Jan" (wk5)
          if (e['visit_bonus'] is Map) ...[
            BonusHero(bonus: (e['visit_bonus'] as Map).cast<String, dynamic>()),
            const SizedBox(height: 16),
          ],
          // One dominant number.
          Container(
            padding: const EdgeInsets.all(BC.padLg),
            decoration: BoxDecoration(color: BC.ink, borderRadius: BorderRadius.circular(BC.rLg)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(l.availableBalance, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(color: Colors.white70, fontWeight: FontWeight.w500))),
                ReadButton(text: l.balanceSpeech(inr(available)), lang: lang, size: 40),
              ]),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(inr(available), maxLines: 1, style: context.tt.displayLarge!.copyWith(color: Colors.white, fontSize: 44)),
              ),
              if ((e['held_inr'] as num) > 0) ...[
                const SizedBox(height: 6),
                Row(children: [
                  const Icon(Icons.lock_clock_rounded, color: BC.pending, size: 18),
                  const SizedBox(width: 6),
                  Expanded(child: Text(l.heldInEscrow(inr(e['held_inr'] as num)), maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.labelLarge!.copyWith(color: BC.pendingInk))),
                ]),
              ],
              const SizedBox(height: 20),
              _WithdrawButton(state: state, earnings: e, reload: reload),
            ]),
          ),
          const SizedBox(height: 16),
          // Same-day pay: today's automatic payouts, or a nudge to add UPI so the money can reach him the same day.
          if (e['paid_today'] is Map && ((e['paid_today'] as Map)['items'] as List).isNotEmpty) ...[
            PaidTodayCard(paidToday: (e['paid_today'] as Map).cast<String, dynamic>()),
            const SizedBox(height: 16),
          ],
          if (e['nudge_add_upi'] == true) ...[
            InfoBanner(icon: Icons.bolt_rounded, color: BC.info, text: l.addUpiNudge, action: l.addUpiAction, onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KycLevel1Screen(state: state)));
              await reload();
            }),
            const SizedBox(height: 16),
          ],
          // payment v3: customers pay most of the price straight to his UPI
          if (e['needs_upi_for_direct'] == true && e['nudge_add_upi'] != true) ...[
            AddUpiNudge(state: state, onSaved: () => reload()),
            const SizedBox(height: 16),
          ],
          if (kyc['nudge_level2'] == true) ...[
            InfoBanner(icon: Icons.verified_user_rounded, color: BC.info, text: l.kycL2Nudge, action: l.addNow, onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KycLevel2Screen(state: state)));
              await reload();
            }),
            const SizedBox(height: 16),
          ],
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: _MiniStat(label: l.totalEarned, value: inr(e['total_earned_inr'] as num))),
            const SizedBox(width: 12),
            Expanded(child: _MiniStat(label: l.paidToBank, value: inr(e['paid_out_inr'] as num))),
          ]),
          if (((e['direct_received_inr'] as num?) ?? 0) > 0) ...[
            const SizedBox(height: 10),
            Row(key: const ValueKey('directReceived'), crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.handshake_rounded, color: BC.money, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(l.p3DirectReceived(inr(e['direct_received_inr'] as num)), style: context.tt.bodyLarge!.copyWith(color: BC.money, fontWeight: FontWeight.w700))),
            ]),
          ],
          if (e['visit_bonus'] is Map) ...[
            const SizedBox(height: 16),
            VisitBonusCard(bonus: (e['visit_bonus'] as Map).cast<String, dynamic>()),
          ],
          const SizedBox(height: 20),
          EarningsInsightsSection(state: state, refresh: refresh),
          const SizedBox(height: 8),
          SectionHeader(l.paymentHistory),
          if (history.isEmpty) EmptyState(icon: Icons.payments_outlined, text: l.noPaymentsYet),
          for (final h in history)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _HistoryRow(h: h, subtitle: _subtitle(l, h), speech: _speech(l, h), lang: lang),
            ),
        ]);
      },
    );
  }

  static String _subtitle(L l, Json h) {
    final date = humanDate(l, h['date'] as String?) ?? '';
    if (h['kind'] == 'payout') return '${l.sentToUpi(h['upi'] as String? ?? '')} · $date';
    if (h['kind'] == 'referral') return '${l.f2RewardRow} · $date';
    final where = '${(h['trades'] as List).map((t) => tradeLabel(l, t as String)).join(', ')} · ${h['locality']}';
    if (h['direct_inr'] is num) {
      // payment v3: the advance through BuildCrew + the balance straight from the customer
      final split = l.p3JobRowSplit(inr((h['advance_inr'] as num?) ?? 0), inr(h['direct_inr'] as num));
      return '$split · $where${date.isEmpty ? '' : ' · $date'}';
    }
    return '${h['state'] == 'held' ? l.waitingForRating : l.received} · $where${date.isEmpty ? '' : ' · $date'}';
  }

  static String _speech(L l, Json h) => h['kind'] == 'referral'
      ? l.f2RewardRow
      : h['kind'] == 'payout'
      ? l.speechPayout(inr(h['amount_inr'] as num))
      : (h['state'] == 'held' ? l.speechHeld(inr(h['amount_inr'] as num)) : l.speechReceived(inr(h['amount_inr'] as num)));
}

/// Withdraw to UPI. Guarded against double taps (a second tap must never pay out twice).
class _WithdrawButton extends StatefulWidget {
  const _WithdrawButton({required this.state, required this.earnings, required this.reload});
  final AppState state;
  final Json earnings;
  final Future<void> Function() reload;
  @override
  State<_WithdrawButton> createState() => _WithdrawButtonState();
}

class _WithdrawButtonState extends State<_WithdrawButton> {
  bool _busy = false;

  Future<void> _withdraw() async {
    if (_busy) return;
    final l = L.of(context);
    final e = widget.earnings;
    final kyc = e['kyc'] as Json;
    setState(() => _busy = true);
    try {
      if (kyc['needs_level1'] == true) {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => KycLevel1Screen(state: widget.state)));
        await widget.reload();
        return;
      }
      final r = await widget.state.api.withdraw();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.check_circle_rounded, color: BC.money, size: 56),
          title: Text(l.withdrawDone(inr(r['amount_inr'] as num)), textAlign: TextAlign.center),
          content: Text(l.withdrawTo(r['upi'] as String), textAlign: TextAlign.center),
          actions: [PrimaryButton(onPressed: () => Navigator.pop(c), label: l.close)],
        ),
      );
      await widget.reload();
    } catch (err) {
      if (mounted) showError(context, err);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final e = widget.earnings;
    final available = e['available_inr'] as num;
    return FilledButton(
      onPressed: available <= 0 || _busy ? null : _withdraw,
      style: FilledButton.styleFrom(
        backgroundColor: BC.money,
        minimumSize: const Size.fromHeight(BC.tap),
        disabledBackgroundColor: _busy ? BC.money : Colors.white12,
        disabledForegroundColor: _busy ? Colors.white : Colors.white38,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (_busy)
          const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
        else
          const Icon(Icons.account_balance_rounded, size: 22),
        const SizedBox(width: 8),
        Flexible(child: BtnLabel(e['upi'] == null ? l.withdrawUpi : l.withdrawToUpi(e['upi'] as String))),
      ]),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.h, required this.subtitle, required this.speech, required this.lang});
  final Json h;
  final String subtitle, speech, lang;
  @override
  Widget build(BuildContext context) {
    final payout = h['kind'] == 'payout';
    final held = h['state'] == 'held';
    final color = payout ? BC.info : (held ? BC.pendingInk : BC.money);
    final icon = payout ? Icons.account_balance_rounded : (held ? Icons.lock_clock_rounded : Icons.south_west_rounded);
    return AppCard(
      // Tap a row to hear it read aloud.
      onTap: () => AudioFocus.instance.speak(speakable(speech, lang), lang, owner: 'hist:$speech', toggle: true),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        IconBadge(icon, color: color, size: 44),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(inr(h['amount_inr'] as num), maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleLarge!.copyWith(fontFeatures: BC.tabular)),
            Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
          ]),
        ),
        const SizedBox(width: 8),
        const Icon(Icons.volume_up_rounded, color: kInkMuted),
      ]),
    );
  }
}

class _MiniStat extends StatelessWidget {
  const _MiniStat({required this.label, required this.value});
  final String label, value;
  @override
  Widget build(BuildContext context) => AppCard(
        padding: const EdgeInsets.all(BC.pad),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value, maxLines: 1, style: context.tt.displaySmall),
          ),
        ]),
      );
}

// ================================================================== S8 Profile
class WorkerProfileTab extends StatefulWidget {
  const WorkerProfileTab({super.key, required this.state, required this.active});
  final AppState state;
  final bool active;
  @override
  State<WorkerProfileTab> createState() => _WorkerProfileTabState();
}

class _WorkerProfileTabState extends State<WorkerProfileTab> {
  bool _toggling = false;

  AppState get state => widget.state;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    if (!widget.active) return const SizedBox.shrink();
    return AsyncList<Json>(
      load: state.api.workerProfile,
      builder: (ctx, p, reload) {
        final b = p['breakdown'] as Json;
        final badges = (p['badges'] as List).cast<String>();
        final history = (p['history'] as List).cast<Json>();
        final kyc = p['kyc'] as Json;
        final online = p['is_online'] == true;
        final selfie = p['selfie'] as String?;
        return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
          SectionHeader(l.wkSecAccount, padding: const EdgeInsets.fromLTRB(2, 4, 2, 8)),
          AppCard(
            padding: const EdgeInsets.all(BC.padLg),
            child: Row(children: [
              CircleAvatar(
                radius: 36,
                backgroundColor: BC.brand,
                foregroundImage: selfie != null && selfie.startsWith('http') && AppImage.allowNetwork ? NetworkImage(selfie) : null,
                child: Text(initials(p['name'] as String? ?? ''), style: context.tt.headlineMedium!.copyWith(color: Colors.white)),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(p['name'] as String? ?? '+91 ${p['phone']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.headlineSmall),
                  if (p['police_verified'] == true) ...[const SizedBox(height: 4), const PoliceBadge(label: true)],
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, runSpacing: 6, children: [for (final t in p['trades'] as List) TradeChip(t as String)]),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          PrimaryButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LabourCardScreen(state: state))),
            color: BC.ink,
            icon: Icons.badge_rounded,
            label: l.myLabourCard,
          ),
          SectionHeader(l.wkSecWork, padding: const EdgeInsets.fromLTRB(2, 18, 2, 8)),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: SwitchListTile(
              value: online,
              onChanged: _toggling
                  ? null
                  : (v) async {
                      setState(() => _toggling = true);
                      try {
                        await state.api.setOnline(v);
                        await reload();
                      } catch (e) {
                        if (context.mounted) showError(context, e);
                      } finally {
                        if (mounted) setState(() => _toggling = false);
                      }
                    },
              title: Text(l.availableForWork, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(l.availableForWorkSub, maxLines: 3, overflow: TextOverflow.ellipsis),
              secondary: Icon(Icons.circle, color: online ? BC.money : kInkMuted, size: 16),
            ),
          ),
          if (p['level_card'] is Map) ...[
            const SizedBox(height: 12),
            LevelCard(
              level: (p['level_card'] as Map).cast<String, dynamic>(),
              streak: (p['streak'] as Map?)?.cast<String, dynamic>(),
              record: (p['warranty_record'] as Map?)?.cast<String, dynamic>(),
            ),
          ],
          const SizedBox(height: 12),
          // Large overall rating + parameter-wise breakdown
          AppCard(
            padding: const EdgeInsets.all(BC.pad),
            child: Column(children: [
              Row(children: [
                StarBadge(b['overall'] as num, big: true),
                const SizedBox(width: 10),
                Expanded(child: Text(l.ratingFromJobs(b['count'] as int), maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle)),
                ReadButton(
                    text: l.ratingSpeech((b['overall'] as num).toStringAsFixed(1), (b['quality'] as num).toStringAsFixed(1),
                        (b['timeliness'] as num).toStringAsFixed(1), (b['behaviour'] as num).toStringAsFixed(1), (b['value_for_money'] as num).toStringAsFixed(1)),
                    lang: state.language ?? 'hi'),
              ]),
              const SizedBox(height: 8),
              RatingBars(breakdown: b),
            ]),
          ),
          if (badges.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (final badge in badges)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: InfoBanner(icon: Icons.workspace_premium_rounded, color: const Color(0xFFB45309),
                    text: badgeLabel(l, badge, b['overall'] as num, b['count'] as int)),
              ),
          ],
          if (history.isNotEmpty) ...[
            SectionHeader(l.workHistory, padding: const EdgeInsets.fromLTRB(2, 18, 2, 8)),
            SizedBox(
              height: 224 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6),
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: history.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (ctx, i) {
                  final h = history[i];
                  return SizedBox(
                    width: 190,
                    child: AppCard(
                      padding: EdgeInsets.zero,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        AppImage(h['photo'] as String?, height: 100, width: 190),
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            StarBadge(h['rating'] as num),
                            Text('${h['locality']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall),
                            if (h['comment'] != null)
                              Text('“${h['comment']}”', maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.caption),
                          ]),
                        ),
                      ]),
                    ),
                  );
                },
              ),
            ),
          ],
          SectionHeader(l.wkSecMoney, padding: const EdgeInsets.fromLTRB(2, 18, 2, 8)),
          KycStatusCard(state: state, kyc: kyc, onChanged: reload, police: (p['police'] as Map?)?.cast<String, dynamic>()),
          // design pass: the shortcuts (availability, UPI, insurance, invite, alerts) get their own heading
          SectionHeader(l.dsSecMore, key: const ValueKey('profileMoreSection'), padding: const EdgeInsets.fromLTRB(2, 18, 2, 8)),
          ...settingsTiles(context, state),
        ]);
      },
    );
  }
}

String initials(String name) =>
    name.trim().isEmpty ? '?' : name.trim().split(RegExp(r'\s+')).take(2).map((w) => w.characters.first).join().toUpperCase();

String badgeLabel(L l, String code, num rating, int count) {
  if (code == 'fast_responder') return l.badgeFast;
  final parts = code.split('_');
  final trade = tradeLabel(l, parts.length > 1 ? parts[1] : 'helper');
  return parts.first == 'trusted' ? l.badgeTrusted(trade, rating.toStringAsFixed(1), count) : l.badgeRising(trade);
}

/// The bonus page (used when the home banner is shown outside the shell): the big banner + the job-by-job card.
class BonusDetailsScreen extends StatelessWidget {
  const BonusDetailsScreen({super.key, required this.state});
  final AppState state;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.p3BonusTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: AsyncList<Json>(
        load: state.api.earnings,
        builder: (ctx, e, reload) {
          final b = (e['visit_bonus'] as Map?)?.cast<String, dynamic>();
          return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: [
            BonusHero(bonus: b),
            if (b != null) ...[const SizedBox(height: 16), VisitBonusCard(bonus: b)],
          ]);
        },
      ),
    );
  }
}
