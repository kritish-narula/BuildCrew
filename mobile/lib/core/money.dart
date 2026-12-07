// Money rules v2 (PAISE integers). Mirror of backend/app/domain/fees.py, offers.py, cash.py and pricing.CITY_SEED -
// keep both in sync. Used by the on-device demo backend (DemoApi) and by screens that preview a price before the
// server answers. The server is always authoritative.
//
//  * The worker keeps 100% of his price (no commission).
//  * Platform fee per worker = fee_per_worker + fee_per_day x max(days - 1, 0), from the job's city row. GST-EXCLUSIVE:
//    18% GST is added on top.
//  * "Govt GST on work": 18% on the labour of a gst_on_labour trade (plumber, carpenter - pending CA confirmation),
//    unless the worker has a GSTIN.
//  * Card payments add 2% "Payment charges"; UPI adds nothing.
//  * Launch offers: first booking (fee waived up to Rs 50 per booking), second booking (Rs 25 off within 30 days of
//    the first), contractor trial (7 days of free team fees). Never stacked with a referral: the larger one applies.

class CityRow {
  const CityRow(this.key, this.displayName, this.stateCode, this.feePerWorkerPaise, this.feePerDayPaise, this.minUnskilled,
      this.minSemiSkilled, this.minSkilled, [this.note]);
  final String key, displayName;
  final String? stateCode;
  final int feePerWorkerPaise, feePerDayPaise;
  final int minUnskilled, minSemiSkilled, minSkilled; // rupees per 8-hour day
  final String? note;

  bool get placeholder => (note ?? '').toLowerCase().contains('placeholder');

  Map<String, dynamic> toJson({String? city}) => {
        'key': key, 'display_name': displayName, 'state_code': stateCode, 'city': city,
        'fee_per_worker_paise': feePerWorkerPaise, 'fee_per_day_paise': feePerDayPaise,
        'fee_per_worker_inr': MoneyRules.inr(feePerWorkerPaise), 'fee_per_day_inr': MoneyRules.inr(feePerDayPaise),
        'min_wage': {'unskilled': minUnskilled, 'semi_skilled': minSemiSkilled, 'skilled': minSkilled},
        'note': note, 'placeholder': placeholder, 'gst_rate_pct': MoneyRules.gstRatePct, 'fee_gst_exclusive': true,
        'card_charge_pct': MoneyRules.cardChargePct, 'trade_gst_on_labour': MoneyRules.tradeGstOnLabour,
      };
}

class FeeBreakdown {
  const FeeBreakdown({
    required this.labourPaise, required this.days, required this.baseFeePaise, required this.offerPaise, required this.offerCode,
    required this.feeGstPaise, required this.labourGstPaise, required this.urgentFeePaise, required this.referralPaise,
    required this.cardChargePaise,
  });
  final int labourPaise, days, baseFeePaise, offerPaise, feeGstPaise, labourGstPaise, urgentFeePaise, referralPaise, cardChargePaise;
  final String? offerCode;

  /// The fee BuildCrew earns (GST excluded).
  int get platformFeePaise => baseFeePaise - offerPaise;
  int get subtotalPaise => labourPaise + labourGstPaise + platformFeePaise + feeGstPaise + urgentFeePaise - referralPaise;
  int get totalPaise => subtotalPaise + cardChargePaise;
  int get workerPayoutPaise => labourPaise;

  /// The demo's payment-row fields (rupees as num, like the rest of DemoApi).
  Map<String, dynamic> toDemoRow() => {
        'labour': MoneyRules.inr(labourPaise), 'days': days, 'base_fee': MoneyRules.inr(baseFeePaise), 'offer': MoneyRules.inr(offerPaise),
        'offer_code': offerCode, 'fee': MoneyRules.inr(platformFeePaise), 'fee_gst': MoneyRules.inr(feeGstPaise),
        'labour_gst': MoneyRules.inr(labourGstPaise), 'urgent_fee': MoneyRules.inr(urgentFeePaise), 'discount': MoneyRules.inr(referralPaise),
        'card': MoneyRules.inr(cardChargePaise), 'amount': MoneyRules.inr(totalPaise), 'payout': MoneyRules.inr(labourPaise),
      };
}

class MoneyRules {
  static const gstRatePct = 18;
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

  /// Admin-editable on the server (trade_settings); the demo uses the seed.
  static const tradeGstOnLabour = <String, bool>{
    'plumber': true, 'carpenter': true, 'mason': false, 'electrician': false, 'painter': false, 'helper': false,
  };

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
      int offerPaise = 0, String? offerCode, int referralPaise = 0, String method = 'upi', int? baseFeePaise}) {
    final d = days < 1 ? 1 : days;
    final base = baseFeePaise ?? baseFee(d, city);
    final offer = offerPaise < 0 ? 0 : (offerPaise > base ? base : offerPaise);
    final fee = base - offer;
    final feeGst = pctOf(fee, gstRatePct);
    final labGst = labourGst ? pctOf(labourPaise, gstRatePct) : 0;
    final referral = referralPaise < 0 ? 0 : (referralPaise > labourPaise ? labourPaise : referralPaise);
    final subtotal = labourPaise + labGst + fee + feeGst + urgentFeePaise - referral;
    final card = method == 'card' ? cardCharge(subtotal) : 0;
    return FeeBreakdown(labourPaise: labourPaise, days: d, baseFeePaise: base, offerPaise: offer, offerCode: offer > 0 ? offerCode : null,
        feeGstPaise: feeGst, labourGstPaise: labGst, urgentFeePaise: urgentFeePaise, referralPaise: referral, cardChargePaise: card);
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

  static const offerLabelEn = {
    'first_booking': 'First booking offer', 'second_booking': 'Second booking offer', 'contractor_trial': 'Contractor 7-day trial',
  };
}
