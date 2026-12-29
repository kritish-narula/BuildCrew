// Money rules v2 (PAISE integers). Mirror of backend/app/domain/fees.py, offers.py, cash.py and pricing.CITY_SEED -
// keep both in sync. Used by the on-device demo backend (DemoApi) and by screens that preview a price before the
// server answers. The server is always authoritative.
//
//  * The worker keeps 100% of his price (no commission).
//  * Platform fee per worker = fee_per_worker + fee_per_day x max(days - 1, 0), from the job's city row. GST-EXCLUSIVE:
//    18% GST is added on top.
//  * "Govt GST on work": the trade's rate (labour_gst_bp, default 500 = 5%: 2.5% CGST + 2.5% SGST or 5% IGST; CGST s.9(5)
//    house-keeping services such as plumbing / carpentry via an ECO) on the labour of a gst_on_labour trade (plumber,
//    carpenter - pending CA confirmation), unless the worker has a GSTIN. GST on BuildCrew's own fees stays 18%.
//  * Card payments add 2% "Payment charges"; UPI adds nothing.
//  * Launch offers: first booking (fee waived up to Rs 50 per booking), second booking (Rs 25 off within 30 days of
//    the first), contractor trial (7 days of free team fees). Never stacked with a referral: the larger one applies.
//
// Payment v3 ("25% advance", single / homeowner jobs; pass advancePct):
//  * Pay now online = 25% of the worker's price (held for him) + visiting fee Rs 20 + platform fee + 18% GST on both fees
//    (+ Govt GST on work, 5%, on the FULL price) + urgent - referral (<= advance) + card charge (2% of the pay-now amount).
//  * Pay later = the other 75%, paid DIRECTLY to the worker (UPI / cash) after the work. Offers never touch the visiting fee.
//  * Visit bonus: up to Rs 20 per job (= the visiting fee) x the customer's stars / 5, paid monthly (bill unchanged).
//  Example: P = Rs 100, fee Rs 30: 25 + 20 + 30 + 9 = Rs 84 now, Rs 75 later. Flagged trade: + Rs 5 (5% of 100) = Rs 89.

class CityRow {
  const CityRow(this.key, this.displayName, this.stateCode, this.feePerWorkerPaise, this.feePerDayPaise, this.minUnskilled,
      this.minSemiSkilled, this.minSkilled, [this.note, this.visitingFeePaise = 2000, this.visitBonusPaise = 2000]);
  final String key, displayName;
  final String? stateCode;
  final int feePerWorkerPaise, feePerDayPaise;
  final int minUnskilled, minSemiSkilled, minSkilled; // rupees per 8-hour day
  final String? note;
  final int visitingFeePaise, visitBonusPaise; // payment v3 (single jobs); the bonus is the worker's MAX share (x stars/5), monthly

  bool get placeholder => (note ?? '').toLowerCase().contains('placeholder');

  Map<String, dynamic> toJson({String? city}) => {
        'key': key, 'display_name': displayName, 'state_code': stateCode, 'city': city,
        'fee_per_worker_paise': feePerWorkerPaise, 'fee_per_day_paise': feePerDayPaise,
        'fee_per_worker_inr': MoneyRules.inr(feePerWorkerPaise), 'fee_per_day_inr': MoneyRules.inr(feePerDayPaise),
        'visiting_fee_paise': visitingFeePaise, 'visiting_fee_inr': MoneyRules.inr(visitingFeePaise),
        'visit_bonus_paise': visitBonusPaise, 'visit_bonus_inr': MoneyRules.inr(visitBonusPaise), 'advance_pct': MoneyRules.advancePct,
        'min_wage': {'unskilled': minUnskilled, 'semi_skilled': minSemiSkilled, 'skilled': minSkilled},
        'note': note, 'placeholder': placeholder, 'gst_rate_pct': MoneyRules.gstRatePct, 'fee_gst_exclusive': true,
        'card_charge_pct': MoneyRules.cardChargePct, 'trade_gst_on_labour': MoneyRules.tradeGstOnLabour,
        'trade_labour_gst_bp': {for (final t in MoneyRules.tradeGstOnLabour.keys) t: MoneyRules.tradeGstBp(t)},
        'labour_gst_bp': MoneyRules.labourGstDefaultBp,
      };
}

class FeeBreakdown {
  const FeeBreakdown({
    required this.labourPaise, required this.days, required this.baseFeePaise, required this.offerPaise, required this.offerCode,
    required this.feeGstPaise, required this.labourGstPaise, required this.urgentFeePaise, required this.referralPaise,
    required this.cardChargePaise, this.advancePaise = 0, this.visitingFeePaise = 0, this.scheme = 'full', this.labourGstBp = 0,
  });
  final int labourPaise, days, baseFeePaise, offerPaise, feeGstPaise, labourGstPaise, urgentFeePaise, referralPaise, cardChargePaise;
  final String? offerCode;
  final int advancePaise, visitingFeePaise; // payment v3 (scheme 'advance')
  final String scheme; // full (team escrow) | advance (single jobs)
  final int labourGstBp; // the "Govt GST on work" rate used (0 = none)

  bool get isAdvance => scheme == 'advance';

  /// What goes to the worker THROUGH BuildCrew: the whole price (full) or the advance.
  int get heldPaise => isAdvance ? advancePaise : labourPaise;

  /// Paid by the customer DIRECTLY to the worker after the work (advance scheme).
  int get balancePaise => isAdvance ? labourPaise - advancePaise : 0;

  /// The platform fee after the offer (GST excluded). The visiting fee is separate.
  int get platformFeePaise => baseFeePaise - offerPaise;

  /// Everything BuildCrew charges as fees (platform fee after offer + visiting fee), GST excluded.
  int get feesPaise => platformFeePaise + visitingFeePaise;
  int get subtotalPaise => heldPaise + labourGstPaise + feesPaise + feeGstPaise + urgentFeePaise - referralPaise;
  int get totalPaise => subtotalPaise + cardChargePaise;
  int get workerPayoutPaise => heldPaise;

  /// The demo's payment-row fields (rupees as num, like the rest of DemoApi).
  Map<String, dynamic> toDemoRow() => {
        'labour': MoneyRules.inr(labourPaise), 'days': days, 'base_fee': MoneyRules.inr(baseFeePaise), 'offer': MoneyRules.inr(offerPaise),
        'offer_code': offerCode, 'fee': MoneyRules.inr(platformFeePaise), 'fee_gst': MoneyRules.inr(feeGstPaise),
        'labour_gst': MoneyRules.inr(labourGstPaise), 'urgent_fee': MoneyRules.inr(urgentFeePaise), 'discount': MoneyRules.inr(referralPaise),
        'card': MoneyRules.inr(cardChargePaise), 'amount': MoneyRules.inr(totalPaise), 'payout': MoneyRules.inr(heldPaise),
        'scheme': scheme, 'advance': MoneyRules.inr(advancePaise), 'balance': MoneyRules.inr(balancePaise),
        'visiting_fee': MoneyRules.inr(visitingFeePaise), 'labour_gst_bp': labourGstBp,
      };
}

class MoneyRules {
  static const gstRatePct = 18; // GST on BuildCrew's own fees (platform fee + visiting fee)
  static const labourGstDefaultBp = 500; // "Govt GST on work" default: 5% (CGST s.9(5)), pending CA confirmation
  static const visitBonusAutoStars = 5.0; // stars used for the visit bonus when the customer never rates (48 h auto-rating)
  static const cardChargePct = 2.0;
  static const cardChargeBp = 200;
  static const workerKeepsPct = 100;
  static const firstBookingCapPaise = 5000;
  static const secondBookingPaise = 2500;
  static const secondBookingDays = 30;
  static const contractorTrialDays = 7;
  static const cashUnpaidBlockOpen = 3;
  static const walletChipsInr = [500, 1000, 2000];
  static const walletMinInr = 100;
  static const walletMaxInr = 50000;
  static const insuranceEnabled = true;
  static const insurancePartnerLive = false;
  static const insuranceCoverInr = 200000;
  static const pmsbyPremiumInr = 20;
  static const platformStateCode = '27';
  // payment v3 (single jobs)
  static const advancePct = 25;
  static const balanceAutoReleaseHours = 48;
  static const balanceReminderHours = 24;
  static const balanceUnpaidBlockOpen = 2;

  /// Admin-editable on the server (trade_settings); the demo uses the seed.
  static const tradeGstOnLabour = <String, bool>{
    'plumber': true, 'carpenter': true, 'mason': false, 'electrician': false, 'painter': false, 'helper': false,
  };

  /// Per-trade "Govt GST on work" rate in basis points (trade_settings.labour_gst_bp); every trade 500 = 5% in the seed.
  static const tradeLabourGstBp = <String, int>{};

  static int tradeGstBp(String trade) => tradeLabourGstBp[trade] ?? labourGstDefaultBp;

  /// The labour GST rate for a hire (bp): 0 when no trade is flagged or the worker has a GSTIN, else the highest rate.
  static int labourGstBp(Iterable<String> trades, {bool workerHasGstin = false}) {
    if (workerHasGstin) return 0;
    var best = 0;
    for (final t in trades) {
      if ((tradeGstOnLabour[t] ?? false) && tradeGstBp(t) > best) best = tradeGstBp(t);
    }
    return best;
  }

  /// 500 -> '5', 250 -> '2.5', 1800 -> '18' (labels like "Govt GST on work (5%)").
  static String rateLabel(num bp) {
    final v = bp / 100;
    return v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');
  }

  /// The "Govt GST on work" rate of a payment view, as a label ('5'): `labour_gst_pct` from the server / demo; an older
  /// answer without it is derived from labour GST / labour (nearest 0.5%).
  static String labourGstRateOf(Map p) {
    final pct = p['labour_gst_pct'] as num?;
    if (pct != null && pct > 0) return rateLabel(pct * 100);
    final lab = (p['labour_inr'] as num?) ?? 0, g = (p['labour_gst_inr'] as num?) ?? 0;
    if (lab > 0 && g > 0) return rateLabel((g * 200 / lab).round() * 50);
    return rateLabel(labourGstDefaultBp);
  }

  /// Visit bonus by rating: max x stars / 5 in paise, rounded half up (stars clamped 0..5, 2 decimals). 2000 @ 4 -> 1600.
  static int bonusByStars(int maxPaise, num stars) {
    var st = (stars * 100).round();
    if (st < 0) st = 0;
    if (st > 500) st = 500;
    return (maxPaise * st + 250) ~/ 500;
  }

  static const tradeSkill = <String, String>{
    'helper': 'unskilled', 'painter': 'semi_skilled', 'mason': 'skilled', 'carpenter': 'skilled', 'plumber': 'skilled', 'electrician': 'skilled',
  };

  /// Seed of the server's city_configs table (fees in paise, wages in rupees/day).
  static const cities = <String, CityRow>{
    'default': CityRow('default', 'Other cities', null, 3000, 500, 783, 868, 954, 'central-sphere placeholder - confirm'),
    'delhi': CityRow('delhi', 'Delhi', '07', 5000, 500, 710, 784, 862),
    'gurgaon': CityRow('gurgaon', 'Gurugram', '06', 5000, 500, 585, 645, 712, 'Haryana: unskilled Rs 15,221/month / 26 days; semi/skilled derived - confirm'),
    'faridabad': CityRow('faridabad', 'Faridabad', '06', 5000, 500, 585, 645, 712, 'Haryana: unskilled Rs 15,221/month / 26 days; semi/skilled derived - confirm'),
    'noida': CityRow('noida', 'Noida', '09', 5000, 500, 500, 550, 620, 'placeholder - confirm'),
    'ghaziabad': CityRow('ghaziabad', 'Ghaziabad', '09', 5000, 500, 500, 550, 620, 'placeholder - confirm'),
    'jalandhar': CityRow('jalandhar', 'Jalandhar', '03', 3000, 500, 519, 560, 610, 'placeholder - confirm'),
  };
  static const aliases = <String, String>{'new delhi': 'delhi', 'delhi ncr': 'delhi', 'gurugram': 'gurgaon', 'greater noida': 'noida'};

  static String cityKey(String? city) {
    var c = (city ?? '').trim().toLowerCase().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).join(' ');
    c = aliases[c] ?? c;
    return cities.containsKey(c) ? c : 'default';
  }

  static CityRow city(String? city) => cities[cityKey(city)]!;

  /// Rupees for display/JSON: whole rupees stay ints (1059), otherwise 2 decimals (5.4).
  static num inr(int paise) => paise % 100 == 0 ? paise ~/ 100 : paise / 100;

  static int paise(num inr) => (inr * 100).round();

  /// rate% of an amount, rounded half up.
  static int pctOf(int amountPaise, int ratePct) => (amountPaise * ratePct + 50) ~/ 100;

  /// basis points of an amount, rounded half up (2% = 200 bp).
  static int bpOf(int amountPaise, int bp) => (amountPaise * bp + 5000) ~/ 10000;

  static int cardCharge(int subtotalPaise) => bpOf(subtotalPaise, cardChargeBp);

  static int baseFee(int days, String? cityName) {
    final r = city(cityName);
    return r.feePerWorkerPaise + r.feePerDayPaise * (days - 1 < 0 ? 0 : days - 1);
  }

  static int hireFee(String? cityName) => city(cityName).feePerWorkerPaise;
  static int visitingFee(String? cityName) => city(cityName).visitingFeePaise;

  /// The worker's MAX visit bonus per job (never more than the visiting fee); he gets max x stars / 5, monthly.
  static int visitBonus(String? cityName) {
    final r = city(cityName);
    return r.visitBonusPaise > r.visitingFeePaise ? r.visitingFeePaise : r.visitBonusPaise;
  }

  /// pct% of the worker's price, rounded half up to the RUPEE (so the balance is whole rupees too).
  static int advanceOf(int pricePaise, [int pct = advancePct]) => (pricePaise * pct + 5000) ~/ 10000 * 100;

  /// UPI ID check, same rule as the server: name@bank.
  static bool validVpa(String? v) => RegExp(r'^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z][a-zA-Z0-9]{1,63}$').hasMatch((v ?? '').trim());

  /// 12-digit UPI reference (UTR).
  static bool validUtr(String? v) => RegExp(r'^\d{12}$').hasMatch((v ?? '').replaceAll(' ', ''));

  /// upi://pay deep link for paying the worker directly (any UPI app).
  static String upiLink({required String vpa, required String name, required int amountPaise, required String note}) {
    final q = 'pa=${Uri.encodeComponent(vpa)}&pn=${Uri.encodeComponent(name)}&am=${(amountPaise / 100).toStringAsFixed(2)}'
        '&cu=INR&tn=${Uri.encodeComponent(note)}';
    return 'upi://pay?$q';
  }

  /// IST month key ('2026-12') and the 1st of the next month when its visit bonuses are paid.
  static String monthOf(DateTime t) {
    final ist = t.toUtc().add(const Duration(hours: 5, minutes: 30));
    return '${ist.year.toString().padLeft(4, '0')}-${ist.month.toString().padLeft(2, '0')}';
  }

  static DateTime bonusPayDate(String month) {
    final y = int.parse(month.substring(0, 4)), m = int.parse(month.substring(5, 7));
    return m == 12 ? DateTime(y + 1, 1, 1) : DateTime(y, m + 1, 1);
  }
  static int dayFee(String? cityName) => city(cityName).feePerDayPaise;

  /// Fee + 18% GST (wallet debits).
  static int withGst(int feePaise) => feePaise + pctOf(feePaise, gstRatePct);

  static bool gstOnLabour(Iterable<String> trades, {bool workerHasGstin = false}) =>
      !workerHasGstin && trades.any((t) => tradeGstOnLabour[t] ?? false);

  static Map<String, int> minWages(String? cityName) {
    final r = city(cityName);
    return {'unskilled': r.minUnskilled, 'semi_skilled': r.minSemiSkilled, 'skilled': r.minSkilled};
  }

  static int minWagePerDay(String trade, [String? cityName]) => minWages(cityName)[tradeSkill[trade] ?? 'skilled']!;

  static FeeBreakdown compute(int labourPaise, {int days = 1, String? city, bool labourGst = false, int urgentFeePaise = 0,
      int offerPaise = 0, String? offerCode, int referralPaise = 0, String method = 'upi', int? baseFeePaise, int? advancePct,
      int? visitingFeePaise, int? labourGstBp}) {
    final d = days < 1 ? 1 : days;
    final base = baseFeePaise ?? baseFee(d, city);
    final offer = offerPaise < 0 ? 0 : (offerPaise > base ? base : offerPaise);
    final fee = base - offer;
    final labBp = labourGstBp ?? (labourGst ? labourGstDefaultBp : 0);
    final labGst = bpOf(labourPaise, labBp < 0 ? 0 : labBp); // always on the FULL price
    final adv = advancePct != null;
    final visit = adv ? (visitingFeePaise ?? visitingFee(city)) : 0;
    final pct = advancePct == null ? 100 : (advancePct < 0 ? 0 : (advancePct > 100 ? 100 : advancePct));
    final held = adv ? advanceOf(labourPaise, pct) : labourPaise;
    final feeGst = pctOf(fee + visit, gstRatePct);
    final referral = referralPaise < 0 ? 0 : (referralPaise > held ? held : referralPaise);
    final subtotal = held + labGst + fee + visit + feeGst + urgentFeePaise - referral;
    final card = method == 'card' ? cardCharge(subtotal) : 0;
    return FeeBreakdown(labourPaise: labourPaise, days: d, baseFeePaise: base, offerPaise: offer, offerCode: offer > 0 ? offerCode : null,
        feeGstPaise: feeGst, labourGstPaise: labGst, urgentFeePaise: urgentFeePaise, referralPaise: referral, cardChargePaise: card,
        advancePaise: adv ? held : 0, visitingFeePaise: visit, scheme: adv ? 'advance' : 'full', labourGstBp: labGst > 0 ? labBp : 0);
  }

  /// The best launch offer for a fee: contractor trial > first booking > second booking on ties. Each "left" amount is what
  /// that offer may still give on this booking (0 = not eligible). Returns (code, paise) or (null, 0).
  static (String?, int) bestOffer(int baseFeePaise, {bool trial = false, int firstLeftPaise = 0, int secondLeftPaise = 0}) {
    if (baseFeePaise <= 0) return (null, 0);
    final cands = <(String, int)>[
      if (trial) ('contractor_trial', baseFeePaise),
      ('first_booking', firstLeftPaise < baseFeePaise ? firstLeftPaise : baseFeePaise),
      ('second_booking', secondLeftPaise < baseFeePaise ? secondLeftPaise : baseFeePaise),
    ];
    var best = cands.first;
    for (final c in cands.skip(1)) {
      if (c.$2 > best.$2) best = c;
    }
    return best.$2 > 0 ? (best.$1, best.$2) : (null, 0);
  }

  /// Offer vs referral: never both. Returns true when the referral discount should be used.
  static bool useReferral(int referralPaise, int offerPaise) => referralPaise > offerPaise;

  /// Exclusive GST -> CGST + SGST halves (never off by a paisa) or IGST.
  static Map<String, int> gstLines(int taxPaise, {bool igst = false}) {
    if (igst) return {'cgst_paise': 0, 'sgst_paise': 0, 'igst_paise': taxPaise};
    final c = taxPaise ~/ 2;
    return {'cgst_paise': c, 'sgst_paise': taxPaise - c, 'igst_paise': 0};
  }

  /// Day fee due at a check-in on a cash site: not on the first worked day (the hire fee covers it), not twice a day,
  /// never beyond the booked days.
  static bool dayFeeDue({required Set<String> workedDays, required String day, required int daysPlanned, required bool alreadyCharged}) =>
      !alreadyCharged && workedDays.isNotEmpty && !workedDays.contains(day) && workedDays.length < daysPlanned;

  static bool cashBlocked(int openUnpaidReports) => openUnpaidReports >= cashUnpaidBlockOpen;

  static bool balanceBlocked(int openBalanceDisputes) => openBalanceDisputes >= balanceUnpaidBlockOpen;

  static const offerLabelEn = {
    'first_booking': 'First booking offer', 'second_booking': 'Second booking offer', 'contractor_trial': 'Contractor 7-day trial',
  };
}
