part of 'demo_api.dart';

/// Demo twin of backend/app/domain/refix.py: a warranty re-fix is SCHEDULED, never instant.
///   requested -> (worker "Choose a time") proposed -> (customer "Confirm") scheduled -> journey from 2 h before the slot
///   customer "Ask for another time" -> requested again (max 3 proposals, then support)
///   worker "Can't do it" -> worker_declined; no answer in 24 h -> escalated (reminder at 12 h); no-show after the slot -> escalated
///   customer "Cancel" (before the worker sets off) -> cancelled
/// Escalations live in `d['refix_escalations']` (the admin side reassigns / closes them; in the demo they simply stay open).
/// Scripted (non device-login) workers propose "Tomorrow, Morning 8-11" ~20 s after a request so the customer side can be seen;
/// nothing is ever done in the name of an account signed in on this phone.
extension _DemoRefix on DemoApi {
  static const scheduleDays = 3; // a visit may be up to 3 dates after the request
  static const responseHours = 24, reminderHours = 12, maxRounds = 3, maxReschedules = 1, startEarlyHours = 2, noShowGraceMin = 60;
  static const autoProposeAfter = Duration(seconds: 20);
  static const slotHoursRf = <String, (int, int)>{'morning': (8, 11), 'afternoon': (12, 15), 'evening': (16, 19)};
  static const declineReasons = ['busy', 'unwell', 'too_far', 'other'];
  static const _waiting = ['requested', 'proposed', 'scheduled'];
  static const _open = ['requested', 'proposed', 'scheduled', 'worker_declined', 'escalated'];

  DateTime _rfDay(DateTime t) => DateTime(t.year, t.month, t.day);
  String _rfIsoDay(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  /// A new re-fix visit waits for the worker to choose a time.
  void _rfInit(Json r, [DateTime? at]) {
    final now = at ?? DateTime.now();
    r
      ..['refix_state'] = 'requested'
      ..['refix_requested_at'] = now.toIso8601String()
      ..['refix_respond_by'] = now.add(const Duration(hours: responseHours)).toIso8601String()
      ..['refix_reminded_at'] = null
      ..['refix_window_until'] = _rfIsoDay(_rfDay(now).add(const Duration(days: scheduleDays)))
      ..['refix_slot'] = null
      ..['refix_slot_start'] = null
      ..['refix_slot_end'] = null
      ..['refix_rounds'] = 0
      ..['refix_reschedules'] = 0
      ..['refix_pref'] = null
      ..['refix_decline_reason'] = null
      ..['refix_escalation'] = null
      ..['refix_day_reminded'] = false;
  }

  Json _rfAsg(Json d, String assignmentId) {
    final a = _row(d, 'assignments', assignmentId);
    if (a['worker_id'] != _me) _err('err.not_found');
    if (a['kind'] != 'refix') _err('err.validation');
    if (a['released_at'] != null) _err('err.hire_cancelled');
    return a;
  }

  Json _rfCustAsg(Json d, String jobId) {
    _own(d, jobId);
    final a = _assignmentFor(d, jobId) ?? _err('err.hire_cancelled');
    if (a['kind'] != 'refix') _err('err.not_found');
    return a;
  }

  void _rfState(Json a, List<String> ok) {
    if (!ok.contains(a['refix_state'])) _err('err.refix_bad_state');
  }

  /// (start, end). A slot is open until it ends (picked "Afternoon 12-3" at 2:10 PM starts 2:30 PM); an exact time
  /// (06:00-21:00 on the half hour) must not be in the past and lasts an hour. Same rules as the backend.
  (DateTime, DateTime) _rfParseSlot(DateTime day, String slot, String? hhmm, DateTime now) {
    final h = slotHoursRf[slot];
    if (h != null) {
      var start = DateTime(day.year, day.month, day.day, h.$1);
      final end = DateTime(day.year, day.month, day.day, h.$2);
      if (!end.isAfter(now)) _err('err.refix_time_past');
      if (start.isBefore(now)) {
        final nxt = DateTime(now.year, now.month, now.day, now.hour).add(Duration(minutes: now.minute < 30 ? 30 : 60));
        start = nxt.isBefore(end) ? nxt : now;
      }
      return (start, end);
    }
    if (slot != 'exact' || hhmm == null) _err('err.validation');
    final parts = hhmm.split(':');
    final hh = parts.isNotEmpty ? int.tryParse(parts[0]) : null;
    final mm = parts.length > 1 ? int.tryParse(parts[1]) : null;
    if (hh == null || mm == null || hh < 6 || hh > 21 || (hh == 21 && mm > 0) || mm % 30 != 0) _err('err.validation');
    final start = DateTime(day.year, day.month, day.day, hh, mm);
    if (start.isBefore(now.subtract(const Duration(minutes: 2)))) _err('err.refix_time_past');
    return (start, start.add(const Duration(hours: 1)));
  }

  void _rfSetSlot(Json a, String day, String slot, String? time, DateTime now) {
    final dd = DateTime.tryParse(day) ?? _err('err.validation');
    final dDay = _rfDay(dd);
    if (dDay.isBefore(_rfDay(now))) _err('err.refix_time_past');
    final until = DateTime.tryParse('${a['refix_window_until'] ?? ''}');
    if (until != null && dDay.isAfter(_rfDay(until))) _err('err.refix_outside_window');
    final (s, e) = _rfParseSlot(dDay, slot, time, now);
    a['refix_slot'] = slot;
    a['refix_slot_start'] = s.toIso8601String();
    a['refix_slot_end'] = e.toIso8601String();
  }

  String _rfWhen(Json a) {
    final s = _at(a['refix_slot_start']);
    if (s == null) return '';
    final h = slotHoursRf[a['refix_slot']];
    String hr(int x) => '${x > 12 ? x - 12 : x}';
    final day = '${s.day}/${s.month}';
    if (h != null) return '$day, ${a['refix_slot']} ${hr(h.$1)}-${hr(h.$2)}';
    return '$day, ${hr(s.hour)}:${s.minute.toString().padLeft(2, '0')} ${s.hour >= 12 ? 'PM' : 'AM'}';
  }

  String _rfFirst(Json d, String? uid) => ((_user(d, uid)['name'] as String?) ?? 'BuildCrew').split(' ').first;

  void _rfSyncJob(Json d, Json a) {
    final j = _row(d, 'jobs', a['job_id'] as String);
    final s = _at(a['refix_slot_start']);
    if (a['refix_state'] == 'scheduled' && s != null) {
      j['scheduled_for'] = s.toIso8601String();
      j['time_slot'] = a['refix_slot'];
      j['start_date'] = _rfIsoDay(s);
    }
  }

  // ---------------------------------------------------------------- escalation (support)
  void _rfEscalate(Json d, Json a, String why, {String? note}) {
    a['refix_escalation'] = why;
    if (a['refix_state'] != 'worker_declined') a['refix_state'] = 'escalated';
    a['refix_respond_by'] = null;
    final list = (d['refix_escalations'] ??= <dynamic>[]) as List;
    if (!list.cast<Map>().any((x) => x['assignment_id'] == a['id'] && x['status'] != 'resolved')) {
      list.add({'id': _id('re'), 'assignment_id': a['id'], 'job_id': a['job_id'], 'why': why, 'note': note, 'status': 'open', 'created_at': _now()});
    }
    _event(a, 'refix_escalated', 'system', reasons: [why], note: note);
    final j = _row(d, 'jobs', a['job_id'] as String);
    final name = _rfFirst(d, a['worker_id'] as String);
    _notify(d, j['customer_id'] as String?, 'refix_escalated', jobId: j['id'] as String?, assignmentId: a['id'] as String?,
        title: "We're arranging your re-fix", titleHi: 'हम आपका काम करवा रहे हैं',
        text: "$name can't come right now. BuildCrew support will arrange it for you.", textHi: '$name अभी नहीं आ सकते। BuildCrew सहायता टीम इंतज़ाम करेगी।');
  }

  // ---------------------------------------------------------------- worker
  Future<Json> _rfPropose(String assignmentId, String day, String slot, String? time, {bool reschedule = false}) async {
    await _lag();
    final d = await _d;
    final a = _rfAsg(d, assignmentId);
    final now = DateTime.now();
    if (reschedule) {
      _rfState(a, const ['scheduled']);
      if (a['journey_started_at'] != null || a['started_at'] != null) _err('err.job_started');
      if (((a['refix_reschedules'] as int?) ?? 0) >= maxReschedules) _err('err.refix_reschedule_used');
      final st = _at(a['refix_slot_start']);
      if (st != null && !now.isBefore(st)) _err('err.refix_reschedule_late');
    } else {
      _rfState(a, const ['requested']);
      if (((a['refix_rounds'] as int?) ?? 0) >= maxRounds) _err('err.refix_bad_state');
    }
    _rfDoPropose(d, a, day, slot, time, now, reschedule: reschedule);
    await _save();
    return {'refix_state': a['refix_state'], 'slot_start': a['refix_slot_start']};
  }

  void _rfDoPropose(Json d, Json a, String day, String slot, String? time, DateTime now, {bool reschedule = false}) {
    _rfSetSlot(a, day, slot, time, now);
    if (reschedule) {
      a['refix_reschedules'] = ((a['refix_reschedules'] as int?) ?? 0) + 1;
      a['refix_day_reminded'] = false;
    } else {
      a['refix_rounds'] = ((a['refix_rounds'] as int?) ?? 0) + 1;
    }
    a['refix_state'] = 'proposed';
    a['refix_respond_by'] = null;
    _event(a, reschedule ? 'refix_rescheduled' : 'refix_proposed', 'worker', note: _rfWhen(a));
    final j = _row(d, 'jobs', a['job_id'] as String);
    final name = _rfFirst(d, a['worker_id'] as String);
    _notify(d, j['customer_id'] as String?, 'refix_time_proposed', jobId: j['id'] as String?, assignmentId: a['id'] as String?, withUser: a['worker_id'] as String?,
        title: '$name suggested a time for the re-fix', titleHi: '$name ने दोबारा ठीक करने का समय बताया',
        text: '${_rfWhen(a)}. Tap to confirm or ask for another time.', textHi: '${_rfWhen(a)}. पक्का करें या दूसरा समय मांगें।');
  }

  Future<Json> _rfDecline(String assignmentId, String reason, String? note) async {
    await _lag();
    final d = await _d;
    final a = _rfAsg(d, assignmentId);
    _rfState(a, const ['requested', 'proposed', 'scheduled']);
    if (a['journey_started_at'] != null || a['started_at'] != null) _err('err.job_started');
    if (!declineReasons.contains(reason)) _err('err.validation');
    _rfDoDecline(d, a, reason, note);
    await _save();
    return {'refix_state': a['refix_state']};
  }

  void _rfDoDecline(Json d, Json a, String reason, String? note) {
    final n = note?.trim();
    a['refix_state'] = 'worker_declined';
    a['refix_decline_reason'] = reason;
    a['refix_slot'] = a['refix_slot_start'] = a['refix_slot_end'] = null;
    final w = _user(d, a['worker_id'] as String);
    w['refix_declines'] = ((w['refix_declines'] as int?) ?? 0) + 1;
    _event(a, 'refix_declined', 'worker', reasons: [reason], note: n == null || n.isEmpty ? null : n);
    _rfEscalate(d, a, 'declined', note: reason);
  }

  // ---------------------------------------------------------------- customer
  Future<Json> _rfConfirm(String jobId) async {
    await _lag();
    final d = await _d;
    final a = _rfCustAsg(d, jobId);
    _rfState(a, const ['proposed']);
    final end = _at(a['refix_slot_end']);
    if (end != null && !end.isAfter(DateTime.now())) _err('err.refix_time_past');
    a['refix_state'] = 'scheduled';
    a['refix_day_reminded'] = false;
    a['refix_pref'] = null;
    _rfSyncJob(d, a);
    _event(a, 'refix_scheduled', 'customer', note: _rfWhen(a));
    final name = _rfFirst(d, _me);
    _notify(d, a['worker_id'] as String?, 'refix_confirmed', jobId: jobId, assignmentId: a['id'] as String?, withUser: _me,
        title: 'Re-fix time confirmed', titleHi: 'दोबारा ठीक करने का समय पक्का',
        text: '$name confirmed ${_rfWhen(a)}. Be there on time.', textHi: '$name ने ${_rfWhen(a)} पक्का किया। समय पर पहुंचें।');
    await _save();
    return {'refix_state': 'scheduled', 'slot_start': a['refix_slot_start']};
  }

  Future<Json> _rfAnother(String jobId, String? day, String? slot) async {
    await _lag();
    final d = await _d;
    final a = _rfCustAsg(d, jobId);
    _rfState(a, const ['proposed']);
    if (slot != null && !slotHoursRf.containsKey(slot)) _err('err.validation');
    final now = DateTime.now();
    if (day != null) {
      final dd = DateTime.tryParse(day) ?? _err('err.validation');
      if (_rfDay(dd).isBefore(_rfDay(now))) _err('err.refix_time_past');
      final until = DateTime.tryParse('${a['refix_window_until'] ?? ''}');
      if (until != null && _rfDay(dd).isAfter(_rfDay(until))) _err('err.refix_outside_window');
    }
    a['refix_pref'] = (day != null || slot != null) ? '${day ?? ''}|${slot ?? ''}' : null;
    _event(a, 'refix_another_time', 'customer', note: a['refix_pref'] as String?);
    if (((a['refix_rounds'] as int?) ?? 0) >= maxRounds) {
      _rfEscalate(d, a, 'too_many_rounds');
      await _save();
      return {'refix_state': a['refix_state']};
    }
    a['refix_state'] = 'requested';
    a['refix_slot'] = a['refix_slot_start'] = a['refix_slot_end'] = null;
    a['refix_respond_by'] = now.add(const Duration(hours: responseHours)).toIso8601String();
    a['refix_reminded_at'] = null;
    a['refix_asked_at'] = _now(); // the scripted worker proposes again ~20 s later
    final name = _rfFirst(d, _me);
    _notify(d, a['worker_id'] as String?, 'refix_another_time', jobId: jobId, assignmentId: a['id'] as String?, withUser: _me,
        title: '$name wants another time', titleHi: '$name दूसरा समय चाहते हैं',
        text: 'Please choose another time for the re-fix.', textHi: 'दोबारा ठीक करने के लिए दूसरा समय चुनें।');
    await _save();
    return {'refix_state': 'requested'};
  }

  Json _rfCancel(Json d, Json a) {
    if (a['refix_state'] == 'cancelled') return {'status': _row(d, 'jobs', a['job_id'] as String)['status'], 'refunded_inr': 0};
    if (a['journey_started_at'] != null || a['started_at'] != null || a['worker_done_at'] != null) _err('err.refix_cancel_late');
    a['refix_state'] = 'cancelled';
    for (final x in ((d['refix_escalations'] as List?) ?? const []).cast<Map>().where((x) => x['assignment_id'] == a['id'])) {
      x['status'] = 'resolved';
    }
    final out = _releaseHire(d, a, 'cancelled', reopen: false);
    final name = _rfFirst(d, _row(d, 'jobs', a['job_id'] as String)['customer_id'] as String?);
    _notify(d, a['worker_id'] as String?, 'refix_cancelled', jobId: a['job_id'] as String?, assignmentId: a['id'] as String?,
        title: 'Re-fix cancelled', titleHi: 'दोबारा ठीक करना रद्द',
        text: "$name cancelled the re-fix visit. You don't need to go.", textHi: '$name ने विज़िट रद्द कर दी। आपको जाने की ज़रूरत नहीं।');
    return out;
  }

  Json _rfNoShow(Json d, Json a) {
    _strike(d, a['worker_id'] as String);
    _event(a, 'refix_no_show', 'customer');
    _rfEscalate(d, a, 'no_show');
    return {'status': _row(d, 'jobs', a['job_id'] as String)['status'], 'refunded_inr': 0, 'refix_state': a['refix_state']};
  }

  // ---------------------------------------------------------------- gates for the normal visit flow
  DateTime? _rfStartFrom(Json a) {
    final s = _at(a['refix_slot_start']);
    if (a['refix_state'] != 'scheduled' || s == null) return null;
    return s.subtract(const Duration(hours: startEarlyHours));
  }

  /// Journey / check-in / start on a re-fix: only once a time is agreed, from 2 h before the slot.
  void _rfEnsureCanGo(Json a) {
    if (a['kind'] != 'refix' || a['started_at'] != null || a['journey_started_at'] != null) return;
    if (a['refix_state'] != 'scheduled') _err('err.refix_not_scheduled');
    final from = _rfStartFrom(a);
    if (from != null && DateTime.now().isBefore(from)) _err('err.refix_too_early');
  }

  DateTime? _rfNoShowAfter(Json a) {
    final end = _at(a['refix_slot_end']);
    if (a['refix_state'] != 'scheduled' || a['journey_started_at'] != null || a['started_at'] != null || a['worker_done_at'] != null || end == null) return null;
    return end.add(const Duration(minutes: noShowGraceMin));
  }

  // ---------------------------------------------------------------- time rules (evaluated on every read, like the backend sweep)
  void _rfTick(Json d, Json a, DateTime now) {
    final st = a['refix_state'];
    final j = _row(d, 'jobs', a['job_id'] as String);
    if (st == 'requested') {
      final by = _at(a['refix_respond_by']);
      if (by != null && !now.isBefore(by)) {
        final w = _user(d, a['worker_id'] as String);
        w['refix_declines'] = ((w['refix_declines'] as int?) ?? 0) + 1;
        _rfEscalate(d, a, 'no_response');
        return;
      }
      if (by != null && a['refix_reminded_at'] == null && !now.isBefore(by.subtract(const Duration(hours: responseHours - reminderHours)))) {
        a['refix_reminded_at'] = now.toIso8601String();
        final name = _rfFirst(d, j['customer_id'] as String?);
        final left = max(1, by.difference(now).inHours);
        _notify(d, a['worker_id'] as String?, 'refix_reminder', jobId: j['id'] as String?, assignmentId: a['id'] as String?,
            title: 'Re-fix request waiting for you', titleHi: 'दोबारा ठीक करने का अनुरोध रुका है',
            text: '$name is waiting. Choose a time within $left hours.', textHi: '$name इंतज़ार कर रहे हैं। $left घंटे में समय चुनें।');
        return;
      }
      final until = DateTime.tryParse('${a['refix_window_until'] ?? ''}');
      if (until != null && _rfDay(now).isAfter(_rfDay(until))) _rfEscalate(d, a, 'window_passed');
      return;
    }
    if (st == 'proposed') {
      final s = _at(a['refix_slot_start']);
      if (s == null || now.isBefore(s)) return;
      final until = DateTime.tryParse('${a['refix_window_until'] ?? ''}');
      final rounds = (a['refix_rounds'] as int?) ?? 0;
      if (rounds >= maxRounds || (until != null && _rfDay(now).isAfter(_rfDay(until)))) {
        _rfEscalate(d, a, rounds >= maxRounds ? 'too_many_rounds' : 'window_passed');
        return;
      }
      a['refix_state'] = 'requested';
      a['refix_slot'] = a['refix_slot_start'] = a['refix_slot_end'] = null;
      a['refix_respond_by'] = now.add(const Duration(hours: responseHours)).toIso8601String();
      a['refix_reminded_at'] = null;
      _event(a, 'refix_lapsed', 'system');
      return;
    }
    if (st == 'scheduled' && a['refix_day_reminded'] != true && a['journey_started_at'] == null) {
      final s = _at(a['refix_slot_start']), e = _at(a['refix_slot_end']);
      if (s == null || now.isBefore(s.subtract(const Duration(hours: 3))) || (e != null && !now.isBefore(e))) return;
      a['refix_day_reminded'] = true;
      final when = _rfWhen(a);
      for (final (uid, other) in [(a['worker_id'] as String?, j['customer_id'] as String?), (j['customer_id'] as String?, a['worker_id'] as String?)]) {
        final name = _rfFirst(d, other);
        _notify(d, uid, 'refix_today', jobId: j['id'] as String?, assignmentId: a['id'] as String?, withUser: other,
            title: 'Re-fix today', titleHi: 'आज दोबारा ठीक करना है', text: '$when with $name.', textHi: '$when, $name के साथ।');
      }
    }
  }

  /// Lazy sweep + the scripted worker: a sample worker (never a device login) proposes tomorrow morning ~20 s after a request.
  void _rfSimulate(Json d, Set<String> logins) {
    final now = DateTime.now();
    for (final a in _all(d, 'assignments').where((a) => a['kind'] == 'refix' && a['released_at'] == null && _waiting.contains(a['refix_state'])).toList()) {
      _rfTick(d, a, now);
      if (a['refix_state'] != 'requested' || logins.contains(a['worker_id'])) continue;
      final since = _at(a['refix_asked_at']) ?? _at(a['refix_requested_at']);
      if (since == null || now.difference(since) < autoProposeAfter) continue;
      if (((a['refix_rounds'] as int?) ?? 0) >= maxRounds) continue;
      // "Tomorrow, Morning 8-11"; after a counter-request: the customer's wish if he gave one, else the day after, evening
      final pref = ((a['refix_pref'] as String?) ?? '|').split('|');
      final rounds = (a['refix_rounds'] as int?) ?? 0;
      var day = _rfIsoDay(_rfDay(now).add(Duration(days: rounds == 0 ? 1 : 2)));
      var slot = rounds == 0 ? 'morning' : 'evening';
      if (pref.isNotEmpty && pref[0].isNotEmpty) day = pref[0];
      if (pref.length > 1 && pref[1].isNotEmpty) slot = pref[1];
      try {
        _rfDoPropose(d, a, day, slot, null, now);
      } on ApiException {
        try {
          _rfDoPropose(d, a, _rfIsoDay(_rfDay(now).add(const Duration(days: 1))), 'morning', null, now);
        } on ApiException {
          // nothing fits: the 24 h rule hands it to support
        }
      }
    }
  }

  // ---------------------------------------------------------------- view
  String _rfPhase(Json d, Json a) {
    final st = a['refix_state'] as String?;
    if (a['released_at'] != null || st == 'cancelled') return 'cancelled';
    if (_row(d, 'jobs', a['job_id'] as String)['status'] == 'completed') return 'done';
    if (a['started_at'] != null || a['worker_done_at'] != null) return 'working';
    if (a['journey_started_at'] != null) return 'on_the_way';
    return switch (st) {
      'requested' => 'waiting_worker',
      'proposed' => 'waiting_customer',
      'worker_declined' || 'escalated' => 'support',
      _ => 'scheduled',
    };
  }

  Json _rfView(Json d, Json a, String viewer) {
    final now = DateTime.now();
    final from = _rfStartFrom(a);
    final pref = (a['refix_pref'] as String?)?.split('|');
    final started = a['journey_started_at'] != null || a['started_at'] != null || a['worker_done_at'] != null;
    final ss = _at(a['refix_slot_start']);
    return {
      'state': a['refix_state'] ?? 'scheduled', 'phase': _rfPhase(d, a),
      'requested_at': a['refix_requested_at'], 'respond_by': a['refix_respond_by'], 'window_until': a['refix_window_until'],
      'slot': a['refix_slot'], 'slot_start': a['refix_slot_start'], 'slot_end': a['refix_slot_end'],
      'rounds': a['refix_rounds'] ?? 0, 'rounds_max': maxRounds,
      'reschedules_left': max(0, maxReschedules - ((a['refix_reschedules'] as int?) ?? 0)),
      'pref': pref == null ? null : {'date': pref[0].isEmpty ? null : pref[0], 'slot': pref.length > 1 && pref[1].isNotEmpty ? pref[1] : null},
      'decline_reason': a['refix_decline_reason'], 'escalation': a['refix_escalation'],
      'start_from': from?.toIso8601String(), 'can_start': a['refix_state'] == 'scheduled' && from != null && !now.isBefore(from),
      'can_cancel': viewer != 'worker' && a['released_at'] == null && _open.contains(a['refix_state']) && !started,
      'can_reschedule': viewer == 'worker' && a['refix_state'] == 'scheduled' && a['journey_started_at'] == null &&
          ((a['refix_reschedules'] as int?) ?? 0) < maxReschedules && ss != null && now.isBefore(ss),
      'response_hours': responseHours, 'schedule_days': scheduleDays, 'start_early_hours': startEarlyHours,
    };
  }
}
