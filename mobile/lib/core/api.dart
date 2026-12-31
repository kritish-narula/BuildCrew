import 'package:dio/dio.dart';

import 'config.dart';
import 'connectivity.dart';
import 'demo_api.dart';
import 'media_util.dart';

typedef Json = Map<String, dynamic>;

/// Hinglish (`en_IN`) is a UI-only language. The server has no Roman-Hindi text, so every API
/// call sends `hi` instead (descriptions are translated to Hindi server-side).
String wireLang(String code) => code == 'en_IN' ? 'hi' : code;

class ApiException implements Exception {
  ApiException(this.code, this.message);
  final String code; // e.g. err.otp_invalid — message is already localised by the server
  final String message;
  bool get isNetwork => code == 'network';
  @override
  String toString() => message;
}

class SessionUser {
  SessionUser({required this.id, required this.phone, required this.role, required this.language, this.name, this.kycLevel = 0,
      this.customerType, this.orgName});
  final String id, phone, role, language;
  final String? name;
  final int kycLevel;
  /// Customers only: `homeowner` or `contractor` (a contractor hires whole teams and sees the Team tab).
  final String? customerType;
  final String? orgName;
  bool get isContractor => role == 'customer' && customerType == 'contractor';

  factory SessionUser.fromJson(Json j) => SessionUser(
        id: j['id'] as String,
        phone: j['phone'] as String,
        role: j['role'] as String,
        language: j['language_code'] as String,
        name: j['name'] as String?,
        kycLevel: (j['kyc_level'] as num?)?.toInt() ?? 0,
        customerType: j['customer_type'] as String?,
        orgName: j['org_name'] as String?,
      );
  Json toJson() => {'id': id, 'phone': phone, 'role': role, 'language_code': language, 'name': name, 'kyc_level': kycLevel,
        'customer_type': customerType, 'org_name': orgName};
}

class AuthResult {
  AuthResult(this.token, this.user, this.homeRoute, {this.referralApplied, this.referralError});
  final String token;
  final SessionUser user;
  final String homeRoute;
  /// Only set when a referral code was sent at sign-up: true = applied, false = [referralError] (an `err.referral_*` code). Sign-up itself never fails because of a bad code.
  final bool? referralApplied;
  final String? referralError;
}

/// One interface for the whole app. [HttpApi] talks to the FastAPI backend; [DemoApi] is a
/// complete on-device simulation (same JSON shapes, same rules) so the APK is fully usable
/// before the backend is deployed. Screens never know which one they are using.
abstract class Api {
  set token(String? t);
  set language(String lang);

  // auth
  Future<void> requestOtp(String phone, String lang);
  Future<AuthResult> verifyOtp(String phone, String code, {String? role, required String lang, String? referralCode, String? deviceId});
  Future<SessionUser> setLanguage(String lang);

  // worker
  Future<List<Json>> workerFeed();
  Future<Json> workerJob(String id);
  Future<Json> placeBid(String jobId, int priceInr, String clientRef);
  Future<List<Json>> myBids();
  Future<void> withdrawBid(String bidId);
  Future<List<Json>> assignments();
  /// Start work needs the customer's 4-digit start code ([code]); wrong -> `err.start_code_invalid`, 5 misses -> `err.start_code_locked`.
  Future<void> startWork(String assignmentId, {String? code});
  Future<Json> attendance(Json body);
  Future<void> rateCustomer(String assignmentId, int clarity, int timelyPayment, String? comment);
  /// "I'm on my way" → customer sees live distance + ETA. Then position updates while travelling.
  Future<void> startJourney(String assignmentId, double? lat, double? lng);
  Future<void> sendLocation(String assignmentId, double lat, double lng);
  /// Worker says the work is finished. At least one "after" proof photo (a key from [upload]) is required;
  /// the customer then confirms, sends it back or reports a problem. Idempotent (safe to replay offline).
  Future<void> markDone(String assignmentId, {List<String> photos = const [], String? note});
  /// Worker: "customer is not confirming / unfair" → dispute, money stays in escrow.
  Future<void> workerDispute(String assignmentId, String reason);
  /// Worker can no longer do a job they were hired for (before starting): refund + job re-opens + strike if paid.
  Future<Json> withdrawHire(String assignmentId);
  /// `{..., paid_today: {total_inr, items: [{amount_inr, upi, state: processing|paid, at}]}, nudge_add_upi}`.
  Future<Json> earnings();
  Future<Json> withdraw();
  /// Optional police verification (admin decides): `{status: pending|verified|rejected}`.
  Future<Json> requestPoliceVerification();
  /// Push-style notices not shown yet: `[{id, kind: payout_sent, amount_inr, upi, state}]`; call [ackNotices] once shown.
  Future<List<Json>> workerNotices();
  Future<void> ackNotices(List<String> ids);
  /// Decline a "hire again" request: the job opens to everyone.
  Future<void> declineDirect(String jobId);
  Future<Json> workerProfile();
  Future<Json> labourCard();
  /// "Not interested": the job leaves this worker's feed. [reason] (optional): `too_far` | `low_pay` | `not_my_work`.
  Future<void> hideJob(String jobId, {String? reason});
  Future<void> unhideJob(String jobId);
  /// "Save for later" (bookmark). Saved jobs that are still open come back from [savedJobs] (same card shape as the feed).
  Future<void> saveJob(String jobId);
  Future<void> unsaveJob(String jobId);
  Future<List<Json>> savedJobs();
  /// Earnings tab: `{weeks: [{start, total_inr}] (8, oldest first), this_week_inr, last_week_inr, change_pct?, days_worked, total_8w_inr,
  /// avg_per_day_inr, best_trade?: {code, total_inr}, best_locality?: {name, total_inr}, history: [{assignment_id, job_id, customer_name,
  /// date, month (yyyy-MM), amount_inr, rating?, locality, trades}]}`.
  Future<Json> earningsInsights();
  Future<void> kycLevel1({required String name, required String upi, String? selfieKey, List<String>? trades});
  Future<void> kycLevel2(String docType, String docKey);
  Future<void> setOnline(bool online);
  /// Worker's current position → feed distances + "jobs near you". (Demo: also moves the
  /// sample jobs to the user's real area so maps, distances and check-in work anywhere.)
  Future<void> updateMyLocation(double lat, double lng);

  // customer
  Future<List<Json>> customerJobs();
  Future<Json> priceEstimate(List<String> trades, String? locality, {List<String?>? texts, String? city});
  Future<Json> createJob(Json body);
  Future<Json> customerJob(String id);
  Future<Json> acceptBid(String jobId, String bidId);
  /// Payment page: quote + fee into escrow. Returns the payment (with method, paid_at, ref). With live Razorpay keys the
  /// FIRST call returns Checkout params instead: `{provider: 'razorpay', order_id, key_id, amount, currency, remaining}`;
  /// open Razorpay Checkout, then call [payJobVerify].
  Future<Json> payJob(String jobId, String method);
  /// After Razorpay Checkout succeeded: the server verifies the HMAC signature, then holds the money in escrow.
  Future<Json> payJobVerify(String jobId, {required String orderId, required String paymentId, required String signature, String method = 'upi'});
  Future<void> completeJob(String jobId);
  Future<Json> rateWorker(String jobId, Json stars);
  /// Cancel: free before a hire; after a hire (work not started) the hire ends and paid money is refunded in
  /// full (`refunded_inr`). After work started → throws `err.job_started_dispute`. Idempotent.
  Future<Json> cancelJob(String jobId);
  /// "Not done yet — send back". [reasons]: incomplete | poor_quality | damage | not_came | other. Rounds 1-2 return
  /// `{outcome: rework, rework_count, rework_left}`; the 3rd disagreement opens a dispute (`outcome: disputed`).
  Future<Json> sendBack(String jobId, {required List<String> reasons, String? note, List<String> photos = const []});
  /// "Choose another worker": ends the hire (refund if paid) and re-opens the job; earlier quotes return.
  Future<Json> reopenJob(String jobId);
  /// "Worker never arrived": allowed 60 min after the ETA. Refund if paid, job re-opens.
  Future<Json> reportNoShow(String jobId);
  /// No quotes yet: remind nearby workers (once per 6 h → `err.nudge_too_soon`).
  Future<void> nudgeJob(String jobId);
  Future<void> dispute(String jobId, String reason);
  /// DEMO ONLY: pretend [by] has passed for this job (timers: 48 h auto-confirm, no-show ETA, support decision).
  /// The real backend throws `err.unsupported`.
  Future<void> demoSkipTime(String jobId, Duration by);
  Future<List<Json>> payments();
  /// [freeOn] (yyyy-MM-dd): only workers who are not busy that day (availability calendar). Cards carry `availability: {day: state}`.
  Future<List<Json>> browseWorkers(String? trade, {String? freeOn});
  Future<Json> workerPublic(String workerId);
  /// "Your workers": `[{...worker summary, last_job_id, jobs_together, last_trade}]` (rated >= 4 by this customer).
  Future<List<Json>> favourites();
  /// Prefill for Post a Job: `{worker, items: [{trade, text_description, description_language}], address_text, lat, lng, city, locality}`.
  Future<Json> rebookDraft({String? jobId, String? workerId});
  /// "Share trip": `{token, url, worker_name, worker_phone_masked, trade, police_verified}` (only while the worker is on the way).
  Future<Json> shareTrip(String jobId);
  /// "Problem came back" inside the warranty window: free re-fix visit by the same worker. Returns `{job_id, assignment_id}`.
  Future<Json> requestRefix(String jobId, {required String reason, List<String> photos = const [], String? assignmentId});
  /// Scheduled re-fix (backend domain/refix.py). The customer confirms the time the worker proposed -> `{refix_state: scheduled}`.
  Future<Json> confirmRefixTime(String refixJobId);
  /// "Ask for another time", optionally with a preferred day (yyyy-MM-dd) and slot (morning | afternoon | evening).
  /// Returns `{refix_state}`: `requested`, or `escalated` after the 3rd proposal (support arranges it).
  Future<Json> askAnotherRefixTime(String refixJobId, {String? day, String? slot});
  /// Worker: "Choose a time" for a re-fix request. [day] yyyy-MM-dd (today .. request + 3 days), [slot] morning | afternoon |
  /// evening | exact ([time] "14:30" for exact). Returns `{refix_state: proposed, slot_start}`.
  Future<Json> proposeRefixTime(String assignmentId, {required String day, required String slot, String? time});
  /// Worker: move an agreed re-fix time once, before the slot starts (the customer confirms the new time).
  Future<Json> rescheduleRefix(String assignmentId, {required String day, required String slot, String? time});
  /// Worker: "Can't do it" ([reason] busy | unwell | too_far | other). Support arranges the re-fix with someone else.
  Future<Json> declineRefix(String assignmentId, {required String reason, String? note});

  // contractor / team hiring
  /// Suggested daily wage per trade: `{items: [{trade, low, median, high, min_wage}]}` (low <= median <= high, low >= min wage).
  Future<Json> wageSuggestion(List<String> trades, String? city);
  /// Roster of a team job: `{summary, workers: [{assignment_id, worker, trade, daily_wage_inr, days_planned, days_worked,
  /// present_today, amount_due_inr, total_inr, payment, rated, settled}], payment_due_inr, payment_due_count}`.
  Future<Json> teamRoster(String jobId);
  /// Rate one team member (mandatory) -> pays the days worked, refunds the rest. Returns `{days_worked, payout_inr, refund_inr}`.
  Future<Json> settleTeamWorker(String jobId, String assignmentId, Json stars);
  /// Contractors: business name shown to workers.
  Future<void> setBusinessName(String name);

  // availability calendar (worker), referrals (both), bills + billing details (customers)
  /// `{horizon_days, online, days: [{day, state: available|half_am|half_pm|busy, source: default|manual|job, default}]}`.
  Future<Json> myAvailability();
  /// Set days (`[{day, state}]`). A day booked by a hire throws `err.day_booked`. Returns the same shape as [myAvailability].
  Future<Json> setAvailability(List<Json> days);
  /// `{code, link, role, rules: {referrer_inr, referee_inr, kind}, max_rewards, invited, joined, first_job_done, rewarded, earned_inr,
  /// pending_credit_inr, referred_by, can_apply, items: [{name, status: joined|first_job_done|reward_paid, reward_inr, at}]}`.
  Future<Json> myReferral();
  /// Enter a friend's code after sign-up (before the first job). Errors: `err.referral_invalid|self|role|already|too_late|device`.
  Future<Json> applyReferral(String code);
  /// Bill data in PAISE: `{bill_no, date, seller, customer, site_address, lines, labour_paise, platform_fee_paise, urgent_fee_paise,
  /// discount_paise, gst: {type, rate_pct, taxable_paise, cgst_paise, sgst_paise, igst_paise, base_paise}, total_paise, payment, verify_url, note}`.
  /// Team sites: one consolidated bill, or one worker's settlement with [assignmentId]. `err.bill_not_ready` until paid.
  Future<Json> jobBill(String jobId, {String? assignmentId});
  /// Customer billing details: `{business_name, gstin, billing_address}`.
  Future<Json> billingDetails();
  /// Save billing details; a bad GSTIN throws `err.gstin_invalid`. Empty string clears a field.
  Future<Json> setBillingDetails({String? businessName, String? gstin, String? billingAddress});

  // sync + notifications
  /// Change feed: `{cursor, full, unread, changed: {jobs, assignments, chats, earnings, notifications}}`.
  /// `since == null` returns a baseline cursor. Cheap: call it instead of re-downloading lists.
  Future<Json> sync(int? since);
  /// `[{id, kind, title, body, job_id, assignment_id, with_user, read, at, link}]`, newest first. [link] is a go_router path.
  Future<List<Json>> notifications({int limit = 40});
  Future<int> unreadNotifications();
  /// Mark [ids] (or everything when null) as read.
  Future<void> markNotificationsRead([List<String>? ids]);
  /// FCM token (only when a Firebase client is configured; see README "Push notifications").
  Future<void> registerPushToken(String token);

  // shared
  Future<Json> upload(String kind, String filePath);
  Future<String> transcribe(String key, String lang);
  Future<List<Json>> chat(String jobId, String withUser);
  Future<void> sendChat(String jobId, String to, String body);
  /// Inbox for both roles, newest first: `{job_id, with_user, with_name, trades, locality,
  /// last_body, last_at, unread}`. Opening a thread via [chat] marks it read.
  Future<List<Json>> chatThreads();
  Future<String> voiceQuery(String text);
  Future<String> supportTicket(String subject, String? transcript);

  // ---- edit a posted job, post again, notification preferences
  /// Edit a job before a hire (`err.job_not_editable` after). Body: `{work_items: [{id, text_description?, audio_key?, audio_duration_sec?,
  /// audio_size_bytes?, remove_photo_ids: [], add_photo_keys: []}], start_date?, scheduled_for?, time_slot?, urgent?}`.
  /// Returns `{id, changed: [photos|voice|description|schedule|urgent], notified_workers, edited_at}`.
  Future<Json> editJob(String jobId, Json body);
  /// Prefill for "Post again": `{items: [{trade, text_description, description_language, photos: [{key, url}], audio: {key, url, duration_sec, size_bytes}?}],
  /// address_text, lat, lng, city, locality}`.
  Future<Json> repostDraft(String jobId);
  /// `{categories: {quotes, work, payments, messages, offers: bool}, quiet: {enabled, start: 'HH:mm', end: 'HH:mm'}}`.
  Future<Json> notificationPrefs();
  /// Partial update (same shape as [notificationPrefs]); returns the full prefs.
  Future<Json> setNotificationPrefs({Map<String, bool>? categories, Json? quiet});

  // ---- AI job summary (see core/ai_summary.dart for the JSON of `ai`)
  /// Review step: "Workers will see ...". Nothing is stored. `{available, text, lang, langs, source, edited, details}`;
  /// `available: false` (or an error) = just hide the card. [photoKeys] / [audioKey] are keys of files already uploaded.
  Future<Json> aiSummarize({required String trade, required String text, String? lang, String? audioKey, String? transcript, List<String> photoKeys = const []});
  /// "Edit summary": the customer's own wording wins for every worker (empty [text] = back to the AI summary). Returns `{ai}`.
  Future<Json> setJobSummary(String jobId, String itemId, String text, {String? lang});

  // ---- money v2 (see core/money.dart): city fees, launch offers, contractor fee wallet + cash wages, worker GSTIN
  /// Fees + minimum daily wages of a city: `{key, display_name, state_code, fee_per_worker_inr, fee_per_day_inr,
  /// min_wage: {unskilled, semi_skilled, skilled}, gst_rate_pct, card_charge_pct, placeholder}`.
  Future<Json> cityConfig(String? city);
  /// Customer Home banner: `{first_booking: bool, first_booking_cap_inr, second_booking_inr, contractor_trial_until?, contractor_trial_active?}`.
  Future<Json> customerOffers();
  /// Contractor's prepaid fee wallet: `{balance_inr, chips_inr, min_inr, max_inr, fees_paid_inr, items: [{kind: topup|hire_fee|day_fee,
  /// amount_inr, fee_inr, gst_inr, offer_code, day, at}]}`.
  Future<Json> feeWallet();
  /// Demo / mock provider: credited at once (returns the wallet). Live Razorpay: Checkout params `{provider: 'razorpay', order_id, ...}`,
  /// then [topupWalletVerify].
  Future<Json> topupWallet(int amountInr);
  Future<Json> topupWalletVerify({required String orderId, required String paymentId, required String signature});
  /// Team site: `escrow` ("Pay workers via BuildCrew (UPI)") or `cash` ("Pay workers in cash myself"). Returns `{wage_mode, wallet}`.
  Future<Json> setWageMode(String jobId, String mode);
  /// Contractor marks a team worker present today (cash site: charges the per-day fee).
  Future<Json> markPresent(String jobId, String assignmentId);
  /// Cash site, worker: "Paisa mila" ([paid] = true) / "Nahi mila" (false) for one worked [day] (yyyy-MM-dd).
  Future<Json> wageConfirm(String assignmentId, String day, bool paid);
  /// Worker's optional GSTIN ('' clears it). A valid GSTIN means BuildCrew adds no "Govt GST on work" to his jobs.
  Future<Json> setWorkerGstin(String gstin);
  /// Payment v3 (homeowner job): "I've paid Rs X" directly to the worker. [method] upi | cash; [utr] optional 12-digit UPI ref.
  /// Returns the balance card (`assignment.balance`).
  Future<Json> markBalancePaid(String jobId, {required String method, String? utr});
  /// Payment v3, worker: "Paisa mila" ([paid] = true, releases the held advance) / "Nahi mila" (false, complaint to BuildCrew).
  Future<Json> confirmBalance(String assignmentId, bool paid);
  /// Worker's UPI ID for direct payments ('' clears it); validated as name@bank. Returns `{upi_id, upi}`.
  Future<Json> setWorkerUpi(String upiId);

  static Api create() => AppConfig.isDemo ? DemoApi() : HttpApi(AppConfig.apiBaseUrl);
}

class HttpApi implements Api {
  HttpApi(String baseUrl)
      : _dio = Dio(BaseOptions(baseUrl: baseUrl, connectTimeout: const Duration(seconds: 12), receiveTimeout: const Duration(seconds: 30)));
  final Dio _dio;
  String? _token;
  String _lang = 'hi';

  @override
  set token(String? t) => _token = t;
  @override
  set language(String lang) => _lang = wireLang(lang);

  Options get _o => Options(headers: {
        if (_token != null) 'Authorization': 'Bearer $_token',
        'Accept-Language': _lang, // server localises every error into this language
      });

  Future<dynamic> _wrap(Future<Response<dynamic>> Function() fn) async {
    try {
      final data = (await fn()).data;
      ConnectivityMonitor.instance.reportOk();
      return data;
    } on DioException catch (e) {
      // a reply from the server (even an error) proves we are online; only a call that never got one counts as offline
      if (e.response != null) {
        ConnectivityMonitor.instance.reportOk();
      } else {
        ConnectivityMonitor.instance.reportFailure();
      }
      final data = e.response?.data;
      final err = data is Map ? data['error'] as Map? : null;
      if (err != null) throw ApiException(err['code'] as String, err['message'] as String);
      throw ApiException('network', '');
    }
  }

  Future<dynamic> _get(String p, [Map<String, dynamic>? q]) => _wrap(() => _dio.get(p, queryParameters: q, options: _o));
  Future<dynamic> _post(String p, [Object? body]) => _wrap(() => _dio.post(p, data: body, options: _o));
  Future<dynamic> _put(String p, Object body) => _wrap(() => _dio.put(p, data: body, options: _o));
  Future<dynamic> _patch(String p, Object body) => _wrap(() => _dio.patch(p, data: body, options: _o));
  List<Json> _list(dynamic d) => [for (final x in d as List) Map<String, dynamic>.from(x as Map)];
  Json _map(dynamic d) => Map<String, dynamic>.from(d as Map);

  @override
  Future<void> requestOtp(String phone, String lang) async {
    _lang = wireLang(lang);
    await _post('/auth/otp/request', {'phone': phone, 'language_code': wireLang(lang)});
  }

  @override
  Future<AuthResult> verifyOtp(String phone, String code, {String? role, required String lang, String? referralCode, String? deviceId}) async {
    _lang = wireLang(lang);
    final contractor = role == 'contractor'; // a customer account of type contractor
    final j = _map(await _post('/auth/otp/verify', {
      'phone': phone, 'code': code, 'role': contractor ? 'customer' : role, 'language_code': wireLang(lang),
      if (contractor) 'customer_type': 'contractor',
      if (referralCode != null && referralCode.isNotEmpty) 'referral_code': referralCode,
      if (deviceId != null) 'device_id': deviceId,
    }));
    return AuthResult(j['token'] as String, SessionUser.fromJson(_map(j['user'])), j['home_route'] as String,
        referralApplied: j['referral_applied'] as bool?, referralError: j['referral_error'] as String?);
  }

  @override
  Future<SessionUser> setLanguage(String lang) async {
    _lang = wireLang(lang);
    return SessionUser.fromJson(_map(await _patch('/me', {'language_code': wireLang(lang)})));
  }

  @override
  Future<List<Json>> workerFeed() async => _list(await _get('/worker/feed'));
  @override
  Future<Json> workerJob(String id) async => _map(await _get('/worker/jobs/$id'));
  @override
  Future<Json> placeBid(String jobId, int priceInr, String clientRef) async =>
      _map(await _post('/worker/bids', {'job_id': jobId, 'price_inr': priceInr, 'client_ref': clientRef}));
  @override
  Future<List<Json>> myBids() async => _list(await _get('/worker/bids'));
  @override
  Future<void> withdrawBid(String bidId) => _post('/worker/bids/$bidId/withdraw');
  @override
  Future<List<Json>> assignments() async => _list(await _get('/worker/assignments'));
  @override
  Future<void> startWork(String assignmentId, {String? code}) => _post('/worker/assignments/$assignmentId/start', {'code': code});
  @override
  Future<Json> attendance(Json body) async => _map(await _post('/worker/attendance', body));
  @override
  Future<void> rateCustomer(String assignmentId, int clarity, int timelyPayment, String? comment) =>
      _post('/worker/assignments/$assignmentId/rate-customer', {'clarity': clarity, 'timely_payment': timelyPayment, 'comment': comment});
  @override
  Future<void> startJourney(String assignmentId, double? lat, double? lng) =>
      _post('/worker/assignments/$assignmentId/journey', {'lat': lat, 'lng': lng});
  @override
  Future<void> sendLocation(String assignmentId, double lat, double lng) =>
      _post('/worker/assignments/$assignmentId/location', {'lat': lat, 'lng': lng});
  @override
  Future<void> markDone(String assignmentId, {List<String> photos = const [], String? note}) =>
      _post('/worker/assignments/$assignmentId/done', {'photos': photos, 'note': note});
  @override
  Future<void> workerDispute(String assignmentId, String reason) => _post('/worker/assignments/$assignmentId/dispute', {'reason': reason});
  @override
  Future<Json> withdrawHire(String assignmentId) async => _map(await _post('/worker/assignments/$assignmentId/withdraw'));
  @override
  Future<Json> earnings() async => _map(await _get('/worker/earnings'));
  @override
  Future<Json> withdraw() async => _map(await _post('/worker/withdraw'));
  @override
  Future<Json> requestPoliceVerification() async => _map(await _post('/worker/police-verification'));
  @override
  Future<List<Json>> workerNotices() async => _list(await _get('/worker/notices'));
  @override
  Future<void> ackNotices(List<String> ids) => _post('/worker/notices/ack', {'ids': ids});
  @override
  Future<void> declineDirect(String jobId) => _post('/worker/jobs/$jobId/decline');
  @override
  Future<Json> workerProfile() async => _map(await _get('/worker/profile'));
  @override
  Future<Json> labourCard() async => _map(await _get('/worker/labour-card'));

  @override
  Future<void> hideJob(String jobId, {String? reason}) => _post('/worker/jobs/$jobId/hide', {if (reason != null) 'reason': reason});
  @override
  Future<void> unhideJob(String jobId) => _wrap(() => _dio.delete('/worker/jobs/$jobId/hide', options: _o));
  @override
  Future<void> saveJob(String jobId) => _post('/worker/jobs/$jobId/save');
  @override
  Future<void> unsaveJob(String jobId) => _wrap(() => _dio.delete('/worker/jobs/$jobId/save', options: _o));
  @override
  Future<List<Json>> savedJobs() async => _list(await _get('/worker/saved'));
  @override
  Future<Json> earningsInsights() async => _map(await _get('/worker/earnings/insights'));
  @override
  Future<void> kycLevel1({required String name, required String upi, String? selfieKey, List<String>? trades}) =>
      _post('/worker/kyc/level1', {'name': name, 'upi_id': upi, 'selfie_key': selfieKey, 'trades': trades});
  @override
  Future<void> kycLevel2(String docType, String docKey) => _post('/worker/kyc/level2', {'doc_type': docType, 'doc_key': docKey});
  @override
  Future<void> setOnline(bool online) => _patch('/worker/profile', {'is_online': online});
  @override
  Future<void> updateMyLocation(double lat, double lng) => _patch('/worker/profile', {'home_lat': lat, 'home_lng': lng});

  @override
  Future<List<Json>> customerJobs() async => _list(await _get('/customer/jobs'));
  @override
  Future<Json> priceEstimate(List<String> trades, String? locality, {List<String?>? texts, String? city}) async =>
      _map(await _get('/customer/price-estimate', {
        'trades': trades.join(','),
        if (locality != null) 'locality': locality,
        if (city != null && city.isNotEmpty) 'city': city,
        if (texts != null) 'texts': texts.map((t) => (t ?? '').replaceAll('|', ' ')).join('|'),
      }));
  @override
  Future<Json> createJob(Json body) async => _map(await _post('/customer/jobs', body));
  @override
  Future<Json> customerJob(String id) async => _map(await _get('/customer/jobs/$id'));
  @override
  Future<Json> acceptBid(String jobId, String bidId) async => _map(await _post('/customer/jobs/$jobId/bids/$bidId/accept'));
  @override
  Future<Json> payJob(String jobId, String method) async => _map(await _post('/customer/jobs/$jobId/pay', {'method': method}));
  @override
  Future<Json> payJobVerify(String jobId, {required String orderId, required String paymentId, required String signature, String method = 'upi'}) async =>
      _map(await _post('/customer/jobs/$jobId/pay', {
        'method': method, 'razorpay_order_id': orderId, 'razorpay_payment_id': paymentId, 'razorpay_signature': signature}));
  @override
  Future<void> completeJob(String jobId) => _post('/customer/jobs/$jobId/complete');
  @override
  Future<Json> rateWorker(String jobId, Json stars) async => _map(await _post('/customer/jobs/$jobId/rate', stars));
  @override
  Future<Json> cancelJob(String jobId) async => _map(await _post('/customer/jobs/$jobId/cancel'));
  @override
  Future<Json> sendBack(String jobId, {required List<String> reasons, String? note, List<String> photos = const []}) async =>
      _map(await _post('/customer/jobs/$jobId/rework', {'reasons': reasons, 'note': note, 'photos': photos}));
  @override
  Future<Json> reopenJob(String jobId) async => _map(await _post('/customer/jobs/$jobId/reopen'));
  @override
  Future<Json> reportNoShow(String jobId) async => _map(await _post('/customer/jobs/$jobId/no-show'));
  @override
  Future<void> nudgeJob(String jobId) => _post('/customer/jobs/$jobId/nudge');
  @override
  Future<void> demoSkipTime(String jobId, Duration by) async => throw ApiException('err.unsupported', '');
  @override
  Future<void> dispute(String jobId, String reason) => _post('/customer/jobs/$jobId/dispute', {'reason': reason});
  @override
  Future<List<Json>> payments() async => _list(await _get('/customer/payments'));
  @override
  Future<List<Json>> browseWorkers(String? trade, {String? freeOn}) async =>
      _list(await _get('/customer/workers', {if (trade != null) 'trade': trade, if (freeOn != null) 'free_on': freeOn}));
  @override
  Future<Json> workerPublic(String workerId) async => _map(await _get('/customer/workers/$workerId'));
  @override
  Future<List<Json>> favourites() async => _list(await _get('/customer/favourites'));
  @override
  Future<Json> rebookDraft({String? jobId, String? workerId}) async =>
      _map(await _get(jobId != null ? '/customer/jobs/$jobId/rebook' : '/customer/workers/$workerId/rebook'));
  @override
  Future<Json> shareTrip(String jobId) async => _map(await _post('/customer/jobs/$jobId/share-trip'));
  @override
  Future<Json> requestRefix(String jobId, {required String reason, List<String> photos = const [], String? assignmentId}) async =>
      _map(await _post('/customer/jobs/$jobId/refix', {'reason': reason, 'photos': photos, if (assignmentId != null) 'assignment_id': assignmentId}));

  @override
  Future<Json> confirmRefixTime(String refixJobId) async => _map(await _post('/customer/jobs/$refixJobId/refix/confirm'));
  @override
  Future<Json> askAnotherRefixTime(String refixJobId, {String? day, String? slot}) async =>
      _map(await _post('/customer/jobs/$refixJobId/refix/another-time', {if (day != null) 'day': day, if (slot != null) 'slot': slot}));
  @override
  Future<Json> proposeRefixTime(String assignmentId, {required String day, required String slot, String? time}) async =>
      _map(await _post('/worker/assignments/$assignmentId/refix/propose', {'day': day, 'slot': slot, if (time != null) 'time': time}));
  @override
  Future<Json> rescheduleRefix(String assignmentId, {required String day, required String slot, String? time}) async =>
      _map(await _post('/worker/assignments/$assignmentId/refix/reschedule', {'day': day, 'slot': slot, if (time != null) 'time': time}));
  @override
  Future<Json> declineRefix(String assignmentId, {required String reason, String? note}) async =>
      _map(await _post('/worker/assignments/$assignmentId/refix/decline', {'reason': reason, if (note != null && note.isNotEmpty) 'note': note}));

  @override
  Future<Json> wageSuggestion(List<String> trades, String? city) async =>
      _map(await _get('/customer/wage-suggestion', {'trades': trades.join(','), if (city != null && city.isNotEmpty) 'city': city}));
  @override
  Future<Json> teamRoster(String jobId) async => _map(await _get('/customer/jobs/$jobId/team'));
  @override
  Future<Json> settleTeamWorker(String jobId, String assignmentId, Json stars) async =>
      _map(await _post('/customer/jobs/$jobId/team/$assignmentId/settle', stars));
  @override
  Future<void> setBusinessName(String name) => _patch('/me', {'business_name': name});

  @override
  Future<Json> myAvailability() async => _map(await _get('/worker/availability'));
  @override
  Future<Json> setAvailability(List<Json> days) async => _map(await _wrap(() => _dio.put('/worker/availability', data: {'days': days}, options: _o)));
  @override
  Future<Json> myReferral() async => _map(await _get('/me/referral'));
  @override
  Future<Json> applyReferral(String code) async => _map(await _post('/me/referral/apply', {'code': code}));
  @override
  Future<Json> jobBill(String jobId, {String? assignmentId}) async =>
      _map(await _get('/customer/jobs/$jobId/bill', {if (assignmentId != null) 'assignment_id': assignmentId}));
  @override
  Future<Json> billingDetails() async {
    final j = _map(await _get('/me'));
    return {'business_name': j['org_name'], 'gstin': j['gstin'], 'billing_address': j['billing_address']};
  }
  @override
  Future<Json> setBillingDetails({String? businessName, String? gstin, String? billingAddress}) async {
    final j = _map(await _patch('/me', {
      if (businessName != null) 'business_name': businessName,
      if (gstin != null) 'gstin': gstin,
      if (billingAddress != null) 'billing_address': billingAddress,
    }));
    return {'business_name': j['org_name'], 'gstin': j['gstin'], 'billing_address': j['billing_address']};
  }

  @override
  Future<Json> sync(int? since) async => _map(await _get('/sync', {if (since != null) 'since': since}));
  @override
  Future<List<Json>> notifications({int limit = 40}) async => _list((_map(await _get('/notifications', {'limit': limit})))['items']);
  @override
  Future<int> unreadNotifications() async => ((_map(await _get('/notifications/unread-count')))['unread'] as num).toInt();
  @override
  Future<void> markNotificationsRead([List<String>? ids]) => _post('/notifications/read', {'ids': ids});
  @override
  Future<Json> aiSummarize({required String trade, required String text, String? lang, String? audioKey, String? transcript, List<String> photoKeys = const []}) async =>
      _map(await _post('/customer/ai/summarize', {
        'trade': trade, 'text': text, 'lang': lang == null ? null : wireLang(lang), 'audio_key': audioKey, 'transcript': transcript, 'photo_keys': photoKeys,
      }));
  @override
  Future<Json> setJobSummary(String jobId, String itemId, String text, {String? lang}) async =>
      _map(await _put('/customer/jobs/$jobId/work-items/$itemId/summary', {'text': text, 'lang': lang == null ? null : wireLang(lang)}));
  @override
  Future<Json> editJob(String jobId, Json body) async => _map(await _patch('/customer/jobs/$jobId', body));
  @override
  Future<Json> repostDraft(String jobId) async => _map(await _get('/customer/jobs/$jobId/repost'));
  @override
  Future<Json> notificationPrefs() async => _map(await _get('/me/notification-prefs'));
  @override
  Future<Json> setNotificationPrefs({Map<String, bool>? categories, Json? quiet}) async =>
      _map(await _wrap(() => _dio.put('/me/notification-prefs', data: {if (categories != null) 'categories': categories, if (quiet != null) 'quiet': quiet}, options: _o)));
  @override
  Future<void> registerPushToken(String token) => _post('/me/push-token', {'token': token, 'platform': 'android'});

  @override
  Future<Json> cityConfig(String? city) async => _map(await _get('/meta/city-config', {if (city != null && city.isNotEmpty) 'city': city}));
  @override
  Future<Json> customerOffers() async => _map(await _get('/customer/offers'));
  @override
  Future<Json> feeWallet() async => _map(await _get('/customer/wallet'));
  @override
  Future<Json> topupWallet(int amountInr) async => _map(await _post('/customer/wallet/topup', {'amount_inr': amountInr}));
  @override
  Future<Json> topupWalletVerify({required String orderId, required String paymentId, required String signature}) async =>
      _map(await _post('/customer/wallet/topup/verify',
          {'razorpay_order_id': orderId, 'razorpay_payment_id': paymentId, 'razorpay_signature': signature}));
  @override
  Future<Json> setWageMode(String jobId, String mode) async => _map(await _post('/customer/jobs/$jobId/wage-mode', {'mode': mode}));
  @override
  Future<Json> markPresent(String jobId, String assignmentId) async =>
      _map(await _post('/customer/jobs/$jobId/team/$assignmentId/present'));
  @override
  Future<Json> wageConfirm(String assignmentId, String day, bool paid) async =>
      _map(await _post('/worker/assignments/$assignmentId/wage-confirm', {'day': day, 'paid': paid}));
  @override
  Future<Json> setWorkerGstin(String gstin) async => _map(await _patch('/worker/profile', {'gstin': gstin}));
  @override
  Future<Json> markBalancePaid(String jobId, {required String method, String? utr}) async =>
      _map(await _post('/customer/jobs/$jobId/balance-paid', {'method': method, if (utr != null && utr.isNotEmpty) 'utr': utr}));
  @override
  Future<Json> confirmBalance(String assignmentId, bool paid) async =>
      _map(await _post('/worker/assignments/$assignmentId/balance-confirm', {'paid': paid}));
  @override
  Future<Json> setWorkerUpi(String upiId) async => _map(await _patch('/worker/profile', {'upi_id': upiId}));

  @override
  Future<Json> upload(String kind, String filePath) async {
    // Low-end phones + 2G/3G: photos are shrunk (<= 1600 px long edge, JPEG ~75 %) before they leave the phone.
    final path = kind == 'audio' ? filePath : await compressImage(filePath);
    return _map(await _wrap(() => _dio.post('/media/upload',
        data: FormData.fromMap({'kind': kind, 'file': MultipartFile.fromFileSync(path, filename: path.split('/').last)}), options: _o)));
  }
  @override
  Future<String> transcribe(String key, String lang) async =>
      (_map(await _post('/media/transcribe', {'key': key, 'lang': wireLang(lang)})))['transcript'] as String;
  @override
  Future<List<Json>> chat(String jobId, String withUser) async => _list(await _get('/jobs/$jobId/chat', {'with': withUser}));
  @override
  Future<void> sendChat(String jobId, String to, String body) => _post('/jobs/$jobId/chat', {'to': to, 'body': body});
  @override
  Future<List<Json>> chatThreads() async => _list(await _get('/chats'));
  @override
  Future<String> voiceQuery(String text) async => (_map(await _post('/voice/query', {'text': text})))['answer'] as String;
  @override
  Future<String> supportTicket(String subject, String? transcript) async =>
      (_map(await _post('/support/tickets', {'subject': subject, 'transcript': transcript, 'channel': 'app'})))['reply'] as String;
}
