import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/demo_api.dart' show DemoApi;
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat1_widgets.dart';
import '../../widgets/media.dart';
import '../../widgets/photo_pick.dart';
import '../../widgets/schedule.dart';
import 'post_job.dart' show minDescription, minPhotos;

/// One work card while editing: what is on the server now + what the customer changed.
class _EditItem {
  _EditItem(Json it)
      : id = it['id'] as String,
        trade = it['trade'] as String,
        original = ((it['text'] as String?) ?? '').trim(),
        lang = (it['original_language'] as String?) ?? 'hi',
        audio = (it['audio'] as Map?)?.cast<String, dynamic>() {
    text.text = original;
    final urls = ((it['photos'] as List?) ?? const []).cast<String>();
    final ids = ((it['photo_ids'] as List?) ?? urls).cast<String>();
    for (var i = 0; i < urls.length && i < ids.length; i++) {
      kept.add({'id': ids[i], 'url': urls[i]});
    }
  }
  final String id, trade, original, lang;
  final text = TextEditingController();
  final List<Json> kept = []; // photos already on the job: {id, url}
  final Set<String> removed = {};
  final List<String> added = []; // new photos, local paths (uploaded on save)
  final Json? audio; // the current voice note: {url, duration_sec, size_kb}
  RecordedNote? newAudio;
  String? newAudioKey;
  bool uploading = false, uploadFailed = false;

  List<Json> get shown => [for (final p in kept) if (!removed.contains(p['id'])) p];
  int get photoCount => shown.length + added.length;
  int get descLength => text.text.trim().length;
  bool get hasVoice => audio != null || newAudio != null;
  bool get changed => removed.isNotEmpty || added.isNotEmpty || newAudio != null || text.text.trim() != original;
}

/// Edit a posted job before anyone is hired (customer job page -> "Edit job"): photos (keep at least 2), voice note,
/// description (50+ characters), day + time slot, and the urgent switch where it is allowed.
/// Workers who already quoted are told to check their price; their quote shows "Job changed after your quote".
class EditJobScreen extends StatefulWidget {
  const EditJobScreen({super.key, required this.state, required this.job});
  final AppState state;

  /// `api.customerJob` result.
  final Json job;
  @override
  State<EditJobScreen> createState() => _EditJobScreenState();
}

class _EditJobScreenState extends State<EditJobScreen> {
  final List<_EditItem> _items = [];
  late DateTime _start;
  String? _slot;
  TimeOfDay? _time;
  bool _scheduleTouched = false, _urgent = false, _urgentTouched = false, _saving = false;

  Json get _job => widget.job;
  String get _lang => widget.state.language ?? 'hi';

  /// Urgent can be switched on only for a single job without a "send to one worker first" request and no lapsed window.
  bool get _urgentAllowed => _job['kind'] != 'team' && _job['direct'] == null && _job['urgent_lapsed'] != true;
  bool get _urgentWasOn => _job['urgent'] == true;
  int get _urgentFee {
    final f = (_job['urgent_fee_inr'] as num?)?.toInt() ?? 0;
    return f > 0 ? f : DemoApi.urgentFee;
  }

  @override
  void initState() {
    super.initState();
    for (final it in (_job['work_items'] as List).cast<Json>()) {
      _items.add(_EditItem(it));
    }
    final at = DateTime.tryParse('${_job['scheduled_for'] ?? ''}')?.toLocal();
    final sd = DateTime.tryParse('${_job['start_date'] ?? ''}');
    final base = at ?? sd ?? DateTime.now().add(const Duration(days: 1));
    final today = DateTime.now();
    _start = base.isBefore(DateTime(today.year, today.month, today.day)) ? today : base;
    _slot = _job['time_slot'] as String?;
    if (_slot == 'exact' && at != null) _time = TimeOfDay(hour: at.hour, minute: at.minute);
    _urgent = _urgentWasOn;
  }

  @override
  void dispose() {
    for (final i in _items) {
      i.text.dispose();
    }
    super.dispose();
  }

  // ---------------------------------------------------------------- schedule (same rules as posting)
  DateTime get _day => DateTime(_start.year, _start.month, _start.day);
  bool get _isToday {
    final n = DateTime.now();
    return _day == DateTime(n.year, n.month, n.day);
  }

  DateTime? get _scheduledFor {
    if (_slot == null) return null;
    if (_slot == 'exact') return _time == null ? null : DateTime(_day.year, _day.month, _day.day, _time!.hour, _time!.minute);
    return DateTime(_day.year, _day.month, _day.day, slotHours[_slot]!.$1);
  }

  bool get _scheduleOk {
    if (_urgent) return true;
    final at = _scheduledFor;
    if (at == null) return false;
    final now = DateTime.now();
    if (_slot == 'exact') return !at.isBefore(now.subtract(const Duration(minutes: 1)));
    return slotStillOpen(_slot!, _day, now);
  }

  static String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  void _pickDay(DateTime day) => setState(() {
        _scheduleTouched = true;
        _start = day;
        if (!_scheduleOk) {
          _slot = null;
          _time = null;
        }
      });

  Future<void> _pickTime() async {
    final now = TimeOfDay.now();
    final t = await showTimePicker(
      context: context,
      initialTime: _time ?? (_isToday ? TimeOfDay(hour: now.hour < 23 ? now.hour + 1 : 23, minute: 0) : const TimeOfDay(hour: 9, minute: 0)),
    );
    if (t == null || !mounted) return;
    if (DateTime(_day.year, _day.month, _day.day, t.hour, t.minute).isBefore(DateTime.now())) {
      showError(context, ApiException('err.schedule_past', ''));
      return;
    }
    setState(() {
      _scheduleTouched = true;
      _slot = 'exact';
      _time = t;
    });
  }

  // ---------------------------------------------------------------- voice
  Future<void> _record(_EditItem w) async {
    final l = L.of(context);
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('voice_consent') != true) {
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.mic_rounded, color: BC.brand, size: 40),
          title: Text(l.voiceNote),
          content: Text(l.voiceConsent, style: const TextStyle(fontSize: 16)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.cancel)),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(l.agree)),
          ],
        ),
      );
      if (ok != true) return;
      await prefs.setBool('voice_consent', true);
    }
    if (!mounted) return;
    final note = await showRecorderSheet(context);
    if (note == null || !mounted) return;
    setState(() {
      w.newAudio = note;
      w.newAudioKey = null;
    });
  }

  // ---------------------------------------------------------------- save
  bool get _dirty => _items.any((i) => i.changed) || _scheduleTouched || (_urgentTouched && _urgent != _urgentWasOn);

  String? _blockReason(L l) {
    for (final (i, w) in _items.indexed) {
      if (w.photoCount < minPhotos) return l.pjNeedPhotos(i + 1, minPhotos - w.photoCount);
      if (w.descLength < minDescription) return l.pjNeedDesc(i + 1, minDescription, w.descLength);
      if (DemoApi.requireVoice && !w.hasVoice) return l.pjNeedVoice(i + 1);
    }
    if (!_urgent && _scheduleTouched && !_scheduleOk) return l.pjNeedTime;
    return null;
  }

  Future<void> _save() async {
    final l = L.of(context);
    setState(() => _saving = true);
    try {
      final api = widget.state.api;
      final edits = <Json>[];
      for (final w in _items) {
        if (!w.changed) continue;
        String? key;
        if (w.newAudio != null) {
          key = w.newAudioKey ??= (await api.upload('audio', w.newAudio!.path))['key'] as String;
        }
        final add = <String>[];
        for (final p in w.added) {
          add.add((await api.upload('photo', p))['key'] as String);
        }
        final text = w.text.text.trim();
        edits.add({
          'id': w.id,
          if (text != w.original) ...{'text_description': text, 'description_language': _lang},
          if (key != null) ...{'audio_key': key, 'audio_duration_sec': w.newAudio!.seconds, 'audio_size_bytes': w.newAudio!.bytes},
          if (w.removed.isNotEmpty) 'remove_photo_ids': w.removed.toList(),
          if (add.isNotEmpty) 'add_photo_keys': add,
        });
      }
      final r = await api.editJob(_job['id'] as String, {
        if (edits.isNotEmpty) 'work_items': edits,
        if (!_urgent && _scheduleTouched) ...{
          'start_date': _ymd(_start), 'scheduled_for': _scheduledFor!.toUtc().toIso8601String(), 'time_slot': _slot,
        },
        if (_urgentTouched && _urgent != _urgentWasOn) 'urgent': _urgent,
      });
      if (!mounted) return;
      final told = (r['notified_workers'] as num?)?.toInt() ?? 0;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            backgroundColor: BC.money,
            content: Text(told > 0 ? l.imp1EditSavedTold(told) : l.imp1EditSaved, style: const TextStyle(fontSize: 15, color: Colors.white))));
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ---------------------------------------------------------------- UI
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final reason = _blockReason(l);
    final quoted = ((_job['bids'] as List?) ?? const []).cast<Json>().where((b) => b['status'] == 'pending').length;
    return PopScope(
      canPop: false, // decided in the callback: typing does not rebuild this widget, so a build-time flag would go stale
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        if (!_dirty || (await confirmDiscard(context) && mounted)) {
          if (mounted) Navigator.of(context).pop();
        }
      },
      child: Scaffold(
      appBar: AppBar(title: Text(l.imp1EditJob)),
      body: Column(children: [
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 16), children: [
            InfoBanner(icon: Icons.notifications_active_outlined, color: BC.info, text: quoted > 0 ? l.imp1EditToldQuoted(quoted) : l.imp1EditSub),
            const SizedBox(height: 14),
            for (final (i, w) in _items.indexed) ...[_card(l, i, w), const SizedBox(height: 14)],
            _scheduleCard(l),
          ]),
        ),
        SafeArea(
          top: false,
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: BC.line))),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (reason != null)
                Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(reason, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, color: BC.pendingInk, fontWeight: FontWeight.w600))),
              PrimaryButton(
                key: const ValueKey('saveEdit'),
                icon: Icons.check_rounded,
                label: l.imp1EditSave,
                busy: _saving,
                onPressed: (_dirty && reason == null && !_saving) ? _save : null,
              ),
            ]),
          ),
        ),
      ]),
      ),
    );
  }

  Widget _card(L l, int index, _EditItem w) {
    final s = TradeStyle.of(w.trade);
    final a = w.newAudio;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: BC.ink, borderRadius: BorderRadius.circular(8)),
              child: Text(l.workN(index + 1), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 8),
            Icon(s.icon, color: s.color),
            const SizedBox(width: 4),
            Expanded(child: Text(tradeLabel(l, w.trade), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: s.color, fontWeight: FontWeight.w700, fontSize: 17))),
          ]),
          const SizedBox(height: 12),
          SizedBox(
            height: 84,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final p in w.shown) _thumb(p['url'] as String, () => setState(() => w.removed.add(p['id'] as String))),
              for (final (i, p) in w.added.indexed) _thumb(p, () => setState(() => w.added.removeAt(i))),
              if (w.photoCount < 5)
                InkWell(
                  key: ValueKey('addPhoto$index'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    final ps = await pickPhotos(context, remaining: 5 - w.photoCount);
                    if (ps.isNotEmpty && mounted) setState(() => w.added.addAll(ps));
                  },
                  child: Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: BC.line, width: 2)),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.add_a_photo_rounded, color: BC.inkSoft),
                      Text('${w.photoCount}/5', style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Icon(w.photoCount >= minPhotos ? Icons.check_circle_rounded : Icons.photo_camera_outlined, size: 16, color: w.photoCount >= minPhotos ? BC.money : BC.pendingInk),
            const SizedBox(width: 6),
            Expanded(
              child: Text(l.pjPhotosCount(w.photoCount, minPhotos),
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: w.photoCount >= minPhotos ? BC.money : BC.pendingInk)),
            ),
          ]),
          const SizedBox(height: 10),
          TextField(
            key: ValueKey('editText$index'),
            controller: w.text,
            minLines: 3,
            maxLines: 5,
            maxLength: 300,
            style: const TextStyle(fontSize: 16),
            decoration: InputDecoration(hintText: l.pjDescHint, counterText: ''),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 4),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Text('${w.descLength}/$minDescription',
                style: TextStyle(fontWeight: FontWeight.w700, fontFeatures: BC.tabular, color: w.descLength >= minDescription ? BC.money : BC.danger)),
          ),
          const SizedBox(height: 10),
          if (a != null) ...[
            AudioPlayerCard(url: a.path, durationSec: a.seconds, sizeKb: a.bytes ~/ 1024, label: l.voiceNoteRecorded(mmss(a.seconds))),
          ] else if (w.audio != null) ...[
            AudioPlayerCard(
                url: w.audio!['url'] as String,
                durationSec: ((w.audio!['duration_sec'] as num?) ?? 1).toInt(),
                sizeKb: (w.audio!['size_kb'] as num?)?.toInt(),
                label: l.customerVoiceNote),
          ],
          const SizedBox(height: 6),
          if (a == null && w.audio == null)
            FilledButton.icon(
              key: ValueKey('recordVoice$index'),
              onPressed: () => _record(w),
              style: FilledButton.styleFrom(backgroundColor: BC.ink),
              icon: const Icon(Icons.mic_rounded, size: 26),
              label: BtnLabel(l.recordVoiceNote),
            )
          else
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(key: ValueKey('reRecord$index'), onPressed: () => _record(w), icon: const Icon(Icons.replay_rounded), label: BtnLabel(l.recordAgain)),
            ),
        ]),
      ),
    );
  }

  Widget _thumb(String url, VoidCallback onRemove) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Stack(children: [
          ClipRRect(borderRadius: BorderRadius.circular(12), child: AppImage(url, width: 84, height: 84)),
          Positioned(
            top: 2,
            right: 2,
            child: GestureDetector(
              onTap: onRemove,
              child: const CircleAvatar(radius: 13, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 16, color: Colors.white)),
            ),
          ),
        ]),
      );

  Widget _scheduleCard(L l) {
    final today = DateTime.now();
    final tomorrow = today.add(const Duration(days: 1));
    final custom = _day.isAfter(DateTime(tomorrow.year, tomorrow.month, tomorrow.day));
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_urgentAllowed) ...[
            UrgentToggle(
                on: _urgent,
                fee: _urgentFee,
                onChanged: (v) => setState(() {
                      _urgent = v;
                      _urgentTouched = true;
                    })),
            const SizedBox(height: 16),
          ],
          if (_urgent)
            Text(l.imp1EditUrgentNote, style: const TextStyle(color: BC.inkSoft, fontSize: 14, height: 1.4))
          else ...[
            Text(l.startDate, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ChoiceChip(selected: _isToday, onSelected: (_) => _pickDay(today), label: Text(l.today, style: const TextStyle(fontSize: 16))),
              ChoiceChip(selected: !_isToday && !custom, onSelected: (_) => _pickDay(tomorrow), label: Text(l.tomorrow, style: const TextStyle(fontSize: 16))),
              ChoiceChip(
                selected: custom,
                avatar: const Icon(Icons.calendar_month_rounded, size: 20),
                label: BtnLabel(custom ? dayText(l, _day) : l.pickDate),
                onSelected: (_) async {
                  final d = await showDatePicker(context: context, firstDate: DateTime(today.year, today.month, today.day), lastDate: today.add(const Duration(days: 90)), initialDate: _day);
                  if (d != null) _pickDay(d);
                },
              ),
            ]),
            const SizedBox(height: 16),
            Text(l.schedTimeTitle, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final slot in timeSlots)
                ChoiceChip(
                  selected: _slot == slot,
                  onSelected: slotStillOpen(slot, _day, DateTime.now())
                      ? (_) => setState(() {
                            _scheduleTouched = true;
                            _slot = slot;
                            _time = null;
                          })
                      : null,
                  label: Text(slotLabel(l, slot), style: const TextStyle(fontSize: 16)),
                ),
              ChoiceChip(
                selected: _slot == 'exact',
                avatar: const Icon(Icons.access_time_rounded, size: 20),
                onSelected: (_) => _pickTime(),
                label: BtnLabel(_slot == 'exact' && _time != null ? _time!.format(context) : l.slotExact),
              ),
            ]),
            if (_scheduledFor != null && _scheduleOk) ...[
              const SizedBox(height: 10),
              ScheduleLine(iso: _scheduledFor!.toIso8601String(), slot: _slot, color: BC.money),
            ],
          ],
        ]),
      ),
    );
  }
}
