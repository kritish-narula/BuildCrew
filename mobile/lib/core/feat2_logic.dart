// Pure Dart (no Flutter) rules for: worker availability, referrals and GST bills.
// Mirrors backend/app/domain/{availability,referrals,billing}.py - keep both in sync. Unit-tested in test/feat2_test.dart.
import 'dart:convert';

typedef J = Map<String, dynamic>;

// ================================================================== availability
const kAvailStates = ['available', 'half_am', 'half_pm', 'busy'];
const kAvailHorizonDays = 14;

/// Tap on a day: available -> half day (morning) -> half day (evening) -> busy -> available.
String nextAvailState(String s) => switch (s) {
      'available' => 'half_am',
      'half_am' => 'half_pm',
      'half_pm' => 'busy',
      _ => 'available',
    };

bool isFreeState(String s) => s != 'busy';

/// yyyy-MM-dd (local date, no time zone surprises).
String dayKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime parseDay(String s) {
  final p = s.split('-');
  return DateTime(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
}

/// Default plan: available Monday-Saturday, Sunday is a rest day.
String defaultAvailState(DateTime d) => d.weekday == DateTime.sunday ? 'busy' : 'available';

/// Quick action "Free all week": the next 7 days become available (days booked by a hire are left alone).
List<J> quickFreeWeek(List<J> days, DateTime today) {
  final end = dateOnly(today).add(const Duration(days: 6));
  return [
    for (final d in days)
      if (!parseDay(d['day'] as String).isAfter(end) && d['source'] != 'job' && d['state'] != 'available') {'day': d['day'], 'state': 'available'}
  ];
}

/// Quick action "Busy tomorrow".
List<J> quickBusyTomorrow(List<J> days, DateTime today) {
  final t = dayKey(dateOnly(today).add(const Duration(days: 1)));
  return [
    for (final d in days)
      if (d['day'] == t && d['source'] != 'job' && d['state'] != 'busy') {'day': t, 'state': 'busy'}
  ];
}

/// What a customer sees on a worker card: "Free tomorrow" / "Free Sat" (or the half-day variants).
class FreeChip {
  const FreeChip(this.day, {required this.tomorrow, required this.half});
  final DateTime day;
  final bool tomorrow, half;
  @override
  bool operator ==(Object o) => o is FreeChip && o.day == day && o.tomorrow == tomorrow && o.half == half;
  @override
  int get hashCode => Object.hash(day, tomorrow, half);
}

/// First day among the next [lookahead] days (starting tomorrow) on which the worker is not busy; null = no chip.
/// [availability] is the `{iso day: state}` map from the worker summary.
FreeChip? freeChip(Map<String, dynamic>? availability, DateTime today, {int lookahead = 4}) {
  if (availability == null || availability.isEmpty) return null;
  final t0 = dateOnly(today);
  for (var i = 1; i <= lookahead; i++) {
    final d = t0.add(Duration(days: i));
    final s = availability[dayKey(d)] as String?;
    if (s != null && isFreeState(s)) return FreeChip(d, tomorrow: i == 1, half: s != 'available');
  }
  return null;
}

/// Is the worker free (not fully busy) on [day] according to the card's map? Unknown days count as free.
bool freeOn(Map<String, dynamic>? availability, DateTime day) {
  final s = availability?[dayKey(day)] as String?;
  return s == null || isFreeState(s);
}

/// Points taken off the best-match score for a quote on a day the worker marked busy / half (mirror of matching.apply_schedule).
(int, String?) scheduleAdjustment(String? explicitState) {
  if (explicitState == 'busy') return (-15, 'busy_on_day');
  if (explicitState == 'half_am' || explicitState == 'half_pm') return (-5, 'half_day');
  return (0, null);
}

int applySchedule(int score, String? explicitState) => (score + scheduleAdjustment(explicitState).$1).clamp(0, 100).toInt();

// ================================================================== referrals
const kReferralMaxRewards = 20;
const kReferralLinkBase = 'https://buildcrew.app/r';

class ReferralRules {
  const ReferralRules({required this.referrerInr, required this.refereeInr, required this.kind});
  final int referrerInr, refereeInr;

  /// earnings = both sides get money added to their earnings; job_discount = new customer's first job is cheaper, referrer's next job too.
  final String kind;
}

ReferralRules referralRules(String role) =>
    role == 'worker' ? const ReferralRules(referrerInr: 50, refereeInr: 50, kind: 'earnings') : const ReferralRules(referrerInr: 100, refereeInr: 100, kind: 'job_discount');

String referralLink(String code) => '$kReferralLinkBase/$code';

String normalizeReferralCode(String s) => s.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

bool looksLikeReferralCode(String s) => RegExp(r'^[A-Z0-9]{4,16}$').hasMatch(normalizeReferralCode(s));

/// NAME + 2 digits, e.g. RAMESH42. [digits] is injected so tests are deterministic.
String makeReferralCode(String? name, String role, int digits) {
  final first = (name ?? '').trim().split(RegExp(r'\s+')).first.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
  final base = first.isEmpty ? (role == 'worker' ? 'WORKER' : 'BUILD') : (first.length > 6 ? first.substring(0, 6) : first);
  return '$base${10 + digits % 90}';
}

/// What a referral pays when the friend's first job is completed. [referrerPaidCount] = paid referrals so far (cap 20).
/// Amounts in rupees. The referee's side is always paid; only the referrer's reward is capped.
({int referrer, int referee, bool capped}) referralPayout(String role, int referrerPaidCount) {
  final r = referralRules(role);
  final capped = referrerPaidCount >= kReferralMaxRewards;
  return (referrer: capped ? 0 : r.referrerInr, referee: r.refereeInr, capped: capped);
}

/// Why a code can't be used (null = fine). Mirrors referrals.apply_code.
String? referralBlocker({
  required String referrerId,
  required String refereeId,
  required String referrerRole,
  required String refereeRole,
  required bool alreadyReferred,
  required bool hasDoneWork,
  String? referrerDevice,
  String? refereeDevice,
  bool deviceAlreadyReferred = false,
}) {
  if (referrerId == refereeId) return 'err.referral_self';
  if (referrerRole != refereeRole) return 'err.referral_role';
  if (alreadyReferred) return 'err.referral_already';
  if (hasDoneWork) return 'err.referral_too_late';
  if (refereeDevice != null && refereeDevice.isNotEmpty && (refereeDevice == referrerDevice || deviceAlreadyReferred)) return 'err.referral_device';
  return null;
}

/// The WhatsApp / share-sheet text: Hindi first, English below, then the link.
String referralMessage({required String code, required String role}) {
  final r = referralRules(role);
  final link = referralLink(code);
  if (role == 'worker') {
    return 'BuildCrew पर काम पाएँ! मेरा कोड $code डालें और पहला काम पूरा होने पर ₹${r.refereeInr} पाएँ।\n'
        'Get daily work on BuildCrew. Use my code $code and earn ₹${r.refereeInr} after your first job.\n$link';
  }
  return 'BuildCrew से भरोसेमंद कारीगर बुलाएँ! मेरा कोड $code डालें और पहले काम पर ₹${r.refereeInr} की छूट पाएँ।\n'
      'Hire trusted workers on BuildCrew. Use my code $code and get ₹${r.refereeInr} off your first job.\n$link';
}

// ================================================================== GST bills (amounts in PAISE)
const kGstRatePct = 18; // GST on BuildCrew's own fees (platform fee + visiting fee)
const kPlatformStateCode = '27';

/// 5 -> '5', 2.5 -> '2.5', 18.0 -> '18' (bill / PDF labels).
String pctLabel(num pct) {
  if (pct == pct.roundToDouble()) return pct.round().toString();
  return pct.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
}

/// The "Govt GST on work" rate of a bill's `gst.labour_gst` block, in % ('5'); old bills without `rate_bp` use `rate_pct`.
num labourGstPct(Map? labourGst) {
  if (labourGst == null) return 0;
  final bp = labourGst['rate_bp'] as num?;
  return bp != null ? bp / 100 : ((labourGst['rate_pct'] as num?) ?? 0);
}

final _gstinRe = RegExp(r'^(0[1-9]|[1-2]\d|3[0-8])[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$');

String normalizeGstin(String s) => s.trim().toUpperCase();

/// 15 characters: 2-digit state, PAN (5 letters, 4 digits, 1 letter), entity number, 'Z', check character.
bool validGstin(String? s) => s != null && _gstinRe.hasMatch(normalizeGstin(s));

/// GST-inclusive [grossPaise] -> taxable value + tax lines. Exact: taxable + cgst + sgst (or igst) == gross.
J gstSplit(int grossPaise, {int ratePct = kGstRatePct, bool igst = false}) {
  final taxable = (grossPaise * 100 * 2 + (100 + ratePct)) ~/ (2 * (100 + ratePct)); // round half up of gross*100/(100+rate)
  final tax = grossPaise - taxable;
  if (igst) return {'rate_pct': ratePct, 'taxable_paise': taxable, 'cgst_paise': 0, 'sgst_paise': 0, 'igst_paise': tax};
  final cgst = tax ~/ 2;
  return {'rate_pct': ratePct, 'taxable_paise': taxable, 'cgst_paise': cgst, 'sgst_paise': tax - cgst, 'igst_paise': 0};
}

/// Indian financial year (Apr-Mar): Nov 2026 -> "2627".
String fiscalYear(DateTime d) {
  final y = d.month >= 4 ? d.year : d.year - 1;
  return '${(y % 100).toString().padLeft(2, '0')}${((y + 1) % 100).toString().padLeft(2, '0')}';
}

String billNumber(String fy, int seq) => 'BC-$fy-${seq.toString().padLeft(6, '0')}';

String billVerifyUrl(String billNo) => 'https://buildcrew.app/b/$billNo';

/// Validates a bill JSON (from the server or the demo) and returns the problems found: [] = the bill adds up.
/// Fee model v2 (GST-exclusive fee): labour + Govt GST on work + platform fee (after offer) + fee GST + urgent fee - referral
/// discount + card charges == total. GST-inclusive bills from before v2 (`gst.inclusive == true`) are checked the old way.
List<String> billProblems(J bill) {
  final out = <String>[];
  int n(String k) => (bill[k] as num?)?.toInt() ?? 0;
  final lines = ((bill['lines'] as List?) ?? const []).cast<Map>();
  final sum = lines.fold<int>(0, (s, l) => s + (l['amount_paise'] as num).toInt());
  if (sum != n('total_paise')) out.add('lines sum $sum != total ${n('total_paise')}');
  final g = (bill['gst'] as Map?)?.cast<String, dynamic>() ?? const {};
  int gi(String k) => (g[k] as num?)?.toInt() ?? 0;
  final inclusive = g['inclusive'] != false; // v2 bills say `inclusive: false`; older ones are GST-inclusive
  // payment v3: labour_paise is the advance held for the worker; the visiting fee is BuildCrew's (GST on it too)
  final visit = n('visiting_fee_paise');
  final parts = n('labour_paise') + n('labour_gst_paise') + n('platform_fee_paise') + visit + n('fee_gst_paise') + n('urgent_fee_paise') -
      n('discount_paise') + n('card_charge_paise');
  if (parts != n('total_paise')) out.add('parts do not add up to the total');
  final base = gi('base_paise');
  if (base != n('platform_fee_paise') + visit + n('urgent_fee_paise')) out.add('GST base must be the platform charges only');
  final tax = gi('cgst_paise') + gi('sgst_paise') + gi('igst_paise');
  if (inclusive) {
    if (gi('taxable_paise') + tax != base) out.add('taxable + tax != GST base');
  } else {
    if (gi('fee_taxable_paise') != n('platform_fee_paise') + visit) out.add('fee GST must be on the platform fee only');
    if (gi('fee_gst_paise') != n('fee_gst_paise')) out.add('fee GST does not match');
  }
  final ci = gi('cgst_paise'), si = gi('sgst_paise');
  // two halved amounts (fee GST + urgent fee GST) can each leave a paisa on the SGST side
  if (g['type'] == 'igst' ? (ci != 0 || si != 0) : gi('igst_paise') != 0 || (ci - si).abs() > (inclusive ? 1 : 2)) out.add('tax split is inconsistent');
  final lg = (g['labour_gst'] as Map?)?.cast<String, dynamic>();
  if (lg != null) {
    final lt = ((lg['cgst_paise'] as num?) ?? 0) + ((lg['sgst_paise'] as num?) ?? 0) + ((lg['igst_paise'] as num?) ?? 0);
    if (lt != n('labour_gst_paise')) out.add('labour GST lines do not add up');
  } else if (n('labour_gst_paise') != 0) {
    out.add('labour GST without its tax lines');
  }
  return out;
}

/// "₹1,530.00" (bills always show paise). No intl dependency: Indian grouping done by hand.
String inrPaise(int paise, {bool symbol = true}) {
  final neg = paise < 0;
  final p = paise.abs();
  final rupees = (p ~/ 100).toString();
  String grouped;
  if (rupees.length <= 3) {
    grouped = rupees;
  } else {
    final head = rupees.substring(0, rupees.length - 3), tail = rupees.substring(rupees.length - 3);
    final parts = <String>[];
    var h = head;
    while (h.length > 2) {
      parts.insert(0, h.substring(h.length - 2));
      h = h.substring(0, h.length - 2);
    }
    if (h.isNotEmpty) parts.insert(0, h);
    grouped = '${parts.join(',')},$tail';
  }
  return '${neg ? '-' : ''}${symbol ? '₹' : ''}$grouped.${(p % 100).toString().padLeft(2, '0')}';
}

/// File name for a downloaded bill.
String billFileName(J bill) => 'BuildCrew-${bill['bill_no']}.pdf';

String prettyJson(Object o) => const JsonEncoder.withIndent('  ').convert(o);
