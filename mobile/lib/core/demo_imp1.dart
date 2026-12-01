part of 'demo_api.dart';

/// Demo twin of backend/app/domain/job_edit.py (edit a posted job before a hire, post again) and the notification
/// preferences (users.notif_prefs). Same rules, same JSON.
extension _DemoImp1 on DemoApi {
  bool _i1CanEdit(Json d, Json j) =>
      j['kind'] != 'team' && (j['status'] == 'open' || j['status'] == 'bidding') && _assignmentFor(d, j['id'] as String) == null;

  /// A pending quote older than the job's last edit (and not re-confirmed since).
  bool _i1JobChanged(Json j, Json? b) {
    if (b == null || b['status'] != 'pending' || j['edited_at'] == null) return false;
    final at = DateTime.tryParse('${j['edited_at']}'), since = DateTime.tryParse('${b['edit_ack'] ?? b['created_at']}');
    return at != null && since != null && at.isAfter(since);
  }

  Future<Json> _i1EditJob(String jobId, Json body) async {
    await _lag();
    final d = await _d;
    final j = _own(d, jobId);
    if (!_i1CanEdit(d, j)) _err('err.job_not_editable');
    final items = (j['items'] as List).cast<Map>().map((e) => e.cast<String, dynamic>()).toList();
    final changed = <String>{};

    // ---- phase 1: validate everything (a failure must never leave a half-edited job behind)
    final plans = <(Json, Json, List<String>, String?, bool)>[];
    final seen = <String>{};
    for (final raw in ((body['work_items'] as List?) ?? const []).cast<Map>()) {
      final e = raw.cast<String, dynamic>();
      final it = items.where((x) => x['id'] == e['id']).firstOrNull;
      if (it == null || !seen.add(e['id'] as String)) _err('err.not_found');
      final photos = [...(it['photos'] as List).cast<String>()];
      for (final id in ((e['remove_photo_ids'] as List?) ?? const []).cast<String>()) {
        if (!photos.remove(id)) _err('err.not_found');
      }
      photos.addAll(((e['add_photo_keys'] as List?) ?? const []).cast<String>().where((k) => k.trim().isNotEmpty));
      if (photos.length < 2) _err('err.photos_required');
      if (photos.length > 5) _err('err.too_many_photos');
      final text = (e['text_description'] as String?)?.trim();
      if (text != null && text.length < 50) _err('err.description_short');
      if (text == null && ((_text(it, it['lang'] as String) ?? '').trim().length) < 50) _err('err.description_short');
      final key = (e['audio_key'] as String?)?.trim() ?? '';
      final newVoice = key.isNotEmpty && key != (it['audio'] as Map?)?['url'];
      if (DemoApi.requireVoice && !newVoice && it['audio'] == null) _err('err.voice_required');
      plans.add((it, e, photos, text, newVoice));
    }
    final wantUrgent = (body['urgent'] as bool?) ?? (j['urgent'] == true);
    var turnOn = false;
    if (wantUrgent && !_urgentLive(j)) {
      if (j['direct_worker'] != null || j['urgent_lapsed'] == true) _err('err.urgent_not_allowed');
      turnOn = true;
    }
    final scheduleGiven = body['start_date'] != null || body['scheduled_for'] != null || body['time_slot'] != null;
    String? newStart, newWhen, newSlot;
    if (!wantUrgent && scheduleGiven) {
      newStart = (body['start_date'] as String?) ?? '${j['start_date']}';
      final n = DateTime.now(), today = DateTime(n.year, n.month, n.day), sd = DateTime.parse(newStart);
      if (DateTime(sd.year, sd.month, sd.day).isAfter(today.add(const Duration(days: 365)))) _err('err.date_too_far');
      newWhen = (body['scheduled_for'] as String?) ?? j['scheduled_for'] as String?;
      newSlot = (body['time_slot'] as String?) ?? j['time_slot'] as String?;
      _validateSchedule({'start_date': newStart, 'scheduled_for': newWhen, 'time_slot': newSlot});
    }

    // ---- phase 2: apply
    for (final (it, e, photos, text, newVoice) in plans) {
      final before = (it['photos'] as List).cast<String>();
      if (photos.length != before.length || !photos.every(before.contains)) {
        it['photos'] = photos;
        changed.add('photos');
      }
      if (text != null && text != (_text(it, it['lang'] as String) ?? '').trim()) {
        final lang = (e['description_language'] as String?) ?? it['lang'] as String;
        it['lang'] = lang;
        it['text'] = {lang: text};
        it.remove('ai_override'); // the correction described the old text (backend: ai.clear)
        if (e['transcript'] != null) it['transcript'] = {lang: e['transcript']};
        changed.add('description');
      }
      if (newVoice) {
        it['audio'] = {'url': e['audio_key'], 'duration_sec': e['audio_duration_sec'], 'size_kb': ((e['audio_size_bytes'] as num?) ?? 0).toInt() ~/ 1024};
        it['muted'] = false;
        it.remove('ai_override');
        if (e['transcript'] == null) it['transcript'] = null;
        changed.add('voice');
      }
    }
    if (turnOn) {
      final now = DateTime.now();
      j['urgent'] = true;
      j['urgent_until'] = now.add(DemoApi.urgentWindow).toIso8601String();
      j['start_date'] = now.toIso8601String().substring(0, 10);
      j['scheduled_for'] = now.toUtc().toIso8601String();
      j['time_slot'] = 'exact';
      _alertUrgent(d, j, {for (final it in items) it['trade']});
      changed.add('urgent');
    } else if (!wantUrgent && j['urgent'] == true) {
      j['urgent'] = false;
      j.remove('urgent_until');
      changed.add('urgent');
    }
    if (newStart != null) {
      final prev = (j['start_date'], j['scheduled_for'], j['time_slot']);
      j['start_date'] = newStart;
      j['scheduled_for'] = newWhen;
      j['time_slot'] = newSlot;
      if (prev != (j['start_date'], j['scheduled_for'], j['time_slot'])) changed.add('schedule');
    }
    if (changed.isEmpty) return {'id': jobId, 'changed': <String>[], 'notified_workers': 0, 'edited_at': j['edited_at']};
    j['edited_at'] = _now();
    final first = (((_user(d)['name'] as String?) ?? 'Customer').trim().split(' ').first);
    var told = 0;
    for (final b in _all(d, 'bids').where((b) => b['job_id'] == jobId && b['status'] == 'pending')) {
      _notify(d, b['worker_id'] as String?, 'job_edited', jobId: jobId, withUser: _me,
          title: 'Job updated', titleHi: 'काम में बदलाव',
          text: '$first updated the job — check before your price stands.', textHi: '$first ने काम में बदलाव किया है — अपना रेट पक्का करने से पहले देख लें।');
      told++;
    }
    await _save();
    return {'id': jobId, 'changed': [for (final c in const ['photos', 'voice', 'description', 'schedule', 'urgent']) if (changed.contains(c)) c],
      'notified_workers': told, 'edited_at': j['edited_at']};
  }

  Future<Json> _i1Repost(String jobId) async {
    await _lag();
    final d = await _d;
    final j = _own(d, jobId);
    if (j['kind'] == 'team') _err('err.validation');
    return {
      'items': [
        for (final it in (j['items'] as List).cast<Map>().map((e) => e.cast<String, dynamic>()))
          {
            'trade': it['trade'], 'text_description': _text(it, it['lang'] as String) ?? '', 'description_language': it['lang'],
            'photos': [for (final p in (it['photos'] as List).cast<String>()) {'key': p, 'url': p}],
            'audio': it['audio'] == null
                ? null
                : {'key': (it['audio'] as Map)['url'], 'url': (it['audio'] as Map)['url'], 'duration_sec': (it['audio'] as Map)['duration_sec'],
                    'size_bytes': (((it['audio'] as Map)['size_kb'] as num?) ?? 0).toInt() * 1024},
          }
      ],
      'address_text': j['address'], 'lat': j['lat'], 'lng': j['lng'], 'city': j['city'], 'locality': j['locality'], 'source_job_id': jobId,
    };
  }

  // ---------------------------------------------------------------- notification preferences (mirror of domain/notify.py prefs_view)
  Json _i1PrefsView(Object? raw) {
    final r = (raw as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    final c = (r['categories'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    final q = (r['quiet'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    String hhmm(Object? v, String fb) {
      final m = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$').firstMatch('$v');
      return m == null ? fb : '${m.group(1)!.padLeft(2, '0')}:${m.group(2)}';
    }

    return {
      'categories': {for (final k in const ['quotes', 'work', 'payments', 'messages', 'offers']) k: c[k] != false},
      'quiet': {'enabled': q['enabled'] == true, 'start': hhmm(q['start'], '22:00'), 'end': hhmm(q['end'], '07:00')},
    };
  }

  Future<Json> _i1Prefs() async {
    final d = await _d;
    return _i1PrefsView(_user(d)['notif_prefs']);
  }

  Future<Json> _i1SetPrefs(Map<String, bool>? categories, Json? quiet) async {
    final d = await _d;
    final u = _user(d);
    final cur = _i1PrefsView(u['notif_prefs']);
    for (final k in (categories ?? const <String, bool>{}).keys) {
      if (!(cur['categories'] as Map).containsKey(k)) _err('err.prefs_invalid');
    }
    (cur['categories'] as Map).addAll(categories ?? const {});
    if (quiet != null) cur['quiet'] = quiet;
    u['notif_prefs'] = _i1PrefsView(cur);
    await _save();
    return _i1PrefsView(u['notif_prefs']);
  }
}
