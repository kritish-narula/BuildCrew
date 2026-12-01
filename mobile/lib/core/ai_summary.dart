import 'api.dart' show Json;

/// On-device twin of `backend/app/services/ai.py` (the rule-based provider + the JSON the apps read). Used by DemoApi so seeded
/// and newly posted demo jobs show a summary instantly. Keep the vocabulary and the output in sync with the Python file.
///
/// A summary (`ai` on every work item, `{text, lang, langs, source, edited, details, at}`):
///  * `text` / `lang`: the summary in the viewer's language (en, hi or en_IN = Hinglish; other languages get hi or en)
///  * `langs`: `{en, hi, en_IN: text}` (the Hinglish UI picks `en_IN`, because the API wire language has no Roman Hindi)
///  * `source`: `claude` | `rules` | `customer` (the customer's own correction wins); `edited`: true for `customer`
///  * `details`: `{trade, tasks: [en], quantities: {points, sqft, ft, days, rooms}, materials_hint: [], urgency: normal|soon|urgent,
///    safety: [], confidence: 0-1}` (materials / safety are already in the viewer's language)
class AiSummary {
  AiSummary._();

  static const storedLangs = ['en', 'hi', 'en_IN'];
  static const qtyKeys = ['points', 'sqft', 'ft', 'days', 'rooms'];
  static const _trades = ['mason', 'plumber', 'electrician', 'carpenter', 'painter', 'helper'];
  static const _limits = {'sqft': 100000, 'ft': 5000, 'days': 365, 'points': 500, 'rooms': 50};

  // ---------------------------------------------------------------- text hygiene
  static const _devDigits = {'०': '0', '१': '1', '२': '2', '३': '3', '४': '4', '५': '5', '६': '6', '७': '7', '८': '8', '९': '9'};
  static String _ascii(String s) => s.split('').map((c) => _devDigits[c] ?? c).join();
  static final _phoneish = RegExp(r'\+?\d[\d\s().\-]{4,}\d');
  static final _email = RegExp(r'[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+');

  /// Strips anything that identifies a person or a place (phone / Aadhaar / pin code digit runs of 6+, e-mails, [extra] strings).
  static String redact(String? text, [List<String> extra = const []]) {
    var t = _ascii(text ?? '');
    for (final e in extra) {
      if (e.trim().length >= 4) t = t.replaceAll(RegExp(RegExp.escape(e.trim()), caseSensitive: false), '[hidden]');
    }
    t = t.replaceAll(_email, '[hidden]');
    t = t.replaceAllMapped(_phoneish, (m) => m[0]!.split('').where((c) => c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57).length >= 6 ? '[hidden]' : m[0]!);
    return t.replaceAll(RegExp(r'\d{6,}'), '[hidden]').trim();
  }

  // ---------------------------------------------------------------- vocabulary (en / hi / Hinglish)
  static const _numWords = <String, int>{
    'ek': 1, 'एक': 1, 'do': 2, 'दो': 2, 'teen': 3, 'तीन': 3, 'char': 4, 'chaar': 4, 'चार': 4, 'paanch': 5, 'panch': 5, 'पांच': 5, 'पाँच': 5,
    'chhe': 6, 'chhah': 6, 'छह': 6, 'saat': 7, 'सात': 7, 'aath': 8, 'आठ': 8, 'nau': 9, 'नौ': 9, 'das': 10, 'दस': 10,
    'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  };
  static final String _num = r'(?<![a-z\d.])(\d+(?:\.\d+)?|' +
      (_numWords.keys.toList()..sort((a, b) => b.length.compareTo(a.length))).map(RegExp.escape).join('|') +
      r')\s*';
  static const _notUnit = r'(?!days?\b|din\b|दिन|ft\b|feet|foot|sq|room|फुट|फीट)';
  static final Map<String, RegExp> _q = {
    'sqft': RegExp(
        '$_num(?:sq\\.?\\s*ft|sqft|sq\\.?\\s*feet|sq\\.?\\s*fit|square\\s*(?:feet|foot|ft)|वर्ग\\s*(?:फुट|फीट|फ़ीट|फ़ुट)|स्क्वायर\\s*(?:फुट|फीट)|स्क्वेयर\\s*(?:फुट|फीट))',
        caseSensitive: false),
    'ft': RegExp('$_num(?:ft|feet|foot|फुट|फीट|फ़ुट)(?![a-z])', caseSensitive: false),
    'days': RegExp('$_num(?:days?|din|dino|दिन|दिनों)(?![a-z])', caseSensitive: false),
    'points': RegExp(
        '$_num(?:$_notUnit[^\\s,.;।\\d]+\\s+){0,2}?(?:points?|pts?|पॉइंट|पॉइन्ट|पाइंट|sockets?|switch(?:es)?|plugs?|सॉकेट|स्विच|lights?|लाइट|fans?|पंखे|पंखा|taps?|नल|टोंटी)(?![a-z])',
        caseSensitive: false),
    'rooms': RegExp('$_num(?:rooms?|कमरे|कमरा|kamre|kamra|bhk|bedrooms?)(?![a-z])', caseSensitive: false),
  };

  static const _gap = r'[^.;,\n।]{0,30}';
  static const _tap = r'tap|nal\b|nalka|नल|टोंटी|tonti|faucet';
  static const _leak = r'leak\w*|tapak\w*|टपक|लीक|drip\w*|रिस|seep\w*|risne|rista';
  static const _repl = r'replace\w*|badal\w*|बदल|change\w*|naya|nayi|नया|नई|\bnew\b';
  static const _pipe = r'pipe|पाइप|pipeline|पाईप';
  static String _both(String a, String b) => '(?:$a)$_gap(?:$b)|(?:$b)$_gap(?:$a)';
  static Map<String, String> _t(String en, String hi, String hing) => {'en': en, 'hi': hi, 'en_IN': hing};

  /// trade -> tasks: (id, regex, labels, materials, skip-if-one-of-these-matched)
  static final Map<String, List<_Task>> _tasks = {
    'plumber': [
      _Task('tap_leak', _both(_tap, _leak), _t('tap leaking', 'नल टपक रहा है', 'nal tapak raha hai'), const []),
      _Task('tap_replace', _both(_tap, _repl), _t('replace tap', 'नल बदलना है', 'nal badalna hai'), const ['tap']),
      _Task('pipe_leak', _both(_pipe, _leak), _t('pipe leaking', 'पाइप से पानी रिस रहा है', 'pipe se paani ris raha hai'), const []),
      _Task('pipe_replace', _both(_pipe, _repl), _t('replace pipe', 'पाइप बदलनी है', 'pipe badalni hai'), const ['pipe', 'fittings']),
      _Task('toilet', r'flush|toilet|commode|कमोड|टॉयलेट|फ्लश', _t('toilet / flush repair', 'टॉयलेट या फ्लश की मरम्मत', 'toilet ya flush ki repair'), const []),
      _Task('drain', r'drain|choke|block|jam\b|नाली|ब्लॉक|जाम|naali|nali', _t('drain blocked', 'नाली जाम है', 'nali jam hai'), const []),
      _Task('tank_motor', r'tank|motor|टंकी|टैंक|मोटर|pump|पंप', _t('tank / motor work', 'टंकी या मोटर का काम', 'tanki ya motor ka kaam'), const []),
      _Task('fit_fixture', _both(r'fit\w*|install\w*|laga\w*|लगा', r'shower|basin|geyser|शॉवर|बेसिन|गीजर'),
          _t('fit shower / basin', 'शॉवर या बेसिन लगाना है', 'shower ya basin lagana hai'), const ['fittings']),
    ],
    'electrician': [
      _Task('fan', r'fan\b|fans\b|पंखा|पंखे|pankha|ceiling', _t('fan fitting or repair', 'पंखा लगाना या ठीक करना', 'pankha lagana ya theek karna'), const ['fan']),
      _Task('switch_socket', r'switch|socket|plug|board|स्विच|सॉकेट|प्लग|बोर्ड', _t('switch / socket work', 'स्विच या सॉकेट का काम', 'switch ya socket ka kaam'), const ['switch', 'socket']),
      _Task('wiring', r'wiring|rewir|wire|taar|तार|वायरिंग|cable|केबल', _t('wiring work', 'वायरिंग का काम', 'wiring ka kaam'), const ['wire']),
      _Task('light', r'light|led\b|tube|bulb|lamp|लाइट|बल्ब|ट्यूब', _t('light fitting', 'लाइट लगाना', 'light lagana'), const ['lights']),
      _Task('mcb', r'mcb|fuse|trip|फ्यूज|एमसीबी|short\s*circuit|शॉर्ट', _t('MCB / fuse fault', 'एमसीबी या फ्यूज की खराबी', 'MCB ya fuse kharab'), const ['mcb']),
      _Task('inverter', r'inverter|geyser|इन्वर्टर|इनवर्टर|गीजर', _t('inverter / geyser connection', 'इन्वर्टर या गीजर का कनेक्शन', 'inverter ya geyser ka connection'), const []),
    ],
    'mason': [
      _Task('compound_wall', r'compound|boundary|chardiwari|चारदीवारी|कम्पाउंड|कंपाउंड', _t('build compound wall', 'चारदीवारी बनानी है', 'compound wall banani hai'), const ['bricks', 'cement', 'sand']),
      _Task('tiles', r'tile|टाइल', _t('tile work', 'टाइल का काम', 'tile ka kaam'), const ['tiles', 'tile adhesive', 'cement']),
      _Task('plaster', r'plaster|प्लास्टर|seelan|सीलन|damp|नमी', _t('plaster / damp repair', 'प्लास्टर या सीलन की मरम्मत', 'plaster ya seelan ki repair'), const ['cement', 'sand']),
      _Task('brick', r'brick|eent|ईंट|partition|पार्टीशन', _t('brick work', 'ईंट की चिनाई', 'eent ka kaam'), const ['bricks', 'cement', 'sand']),
      _Task('floor', r'floor|farsh|फर्श|फ़र्श', _t('floor repair', 'फर्श की मरम्मत', 'farsh ki repair'), const ['cement', 'sand']),
      _Task('wall', r'wall|deewar|diwar|दीवार', _t('wall work', 'दीवार का काम', 'deewar ka kaam'), const [], skip: ['compound_wall', 'brick', 'plaster', 'tiles']),
    ],
    'carpenter': [
      _Task('door', r'door|darwaz|दरवाज|किवाड़|kiwad', _t('door repair / fitting', 'दरवाज़े का काम', 'darwaze ka kaam'), const ['hinges']),
      _Task('furniture', r'furniture|bed\b|table|chair|sofa|फर्नीचर|पलंग|मेज|कुर्सी', _t('furniture repair', 'फर्नीचर की मरम्मत', 'furniture ki repair'), const ['wood']),
      _Task('cupboard', r'cupboard|wardrobe|almirah|alamari|अलमारी|कबर्ड', _t('cupboard / wardrobe work', 'अलमारी का काम', 'almirah ka kaam'), const ['plywood', 'hinges']),
      _Task('shelf', r'shelf|shelves|rack|शेल्फ|रैक', _t('make shelf', 'शेल्फ बनाना', 'shelf banana'), const ['plywood']),
      _Task('window', r'window|khidki|खिड़की|खिडकी', _t('window frame work', 'खिड़की का काम', 'khidki ka kaam'), const ['wood']),
      _Task('kitchen', r'modular|kitchen\s*(?:cabinet|unit)|मॉड्यूलर', _t('modular kitchen work', 'मॉड्यूलर किचन का काम', 'modular kitchen ka kaam'), const ['plywood']),
    ],
    'painter': [
      _Task('wall_paint', r'paint|colour|color|rang\b|रंग|पेंट|पेन्ट|whitewash|safedi|सफेदी|सफ़ेदी', _t('wall painting', 'दीवार की पेंटिंग', 'deewar ki painting'), const ['paint']),
      _Task('putty', r'putty|texture|पुट्टी|टेक्सचर', _t('putty / texture work', 'पुट्टी या टेक्सचर का काम', 'putty ya texture ka kaam'), const ['putty']),
      _Task('waterproof', r'waterproof|seepage|वाटरप्रूफ|सीलन|seelan', _t('waterproofing', 'वाटरप्रूफिंग', 'waterproofing'), const ['waterproofing compound']),
      _Task('grill', r'grill|ग्रिल|\bgate\b|गेट', _t('door / grill painting', 'दरवाज़े या ग्रिल की पेंटिंग', 'darwaze ya grill ki painting'), const ['paint']),
    ],
    'helper': [
      _Task('shifting', r'shift|carry|dhulai|ढुलाई|उठा|सामान|saman|material|माल', _t('shift material', 'सामान उठाना / ढुलाई', 'saman uthana / dhulai'), const []),
      _Task('cleaning', r'clean|safai|सफाई|debris|malba|मलबा|कचरा', _t('site cleaning / debris removal', 'सफाई और मलबा हटाना', 'safai aur malba hatana'), const []),
      _Task('helper', r'helper|labour|labor|majdoor|मजदूर|मज़दूर', _t('helper for the main worker', 'मुख्य कारीगर के साथ मदद', 'mistri ke saath madad'), const []),
    ],
  };
  static const _plumbFixture = {'tap_leak', 'tap_replace', 'pipe_leak', 'pipe_replace', 'toilet'};
  static final _wholePipeline = RegExp(r'pipeline|पाइपलाइन|full flat|repip', caseSensitive: false); // a whole-flat job is priced per day

  static final List<(RegExp, Map<String, String>)> _places = [
    (RegExp(r'bathroom|washroom|bath\s*room|बाथरूम|बाथ रूम', caseSensitive: false), _t('Bathroom', 'बाथरूम', 'Bathroom')),
    (RegExp(r'kitchen|रसोई|किचन|rasoi', caseSensitive: false), _t('Kitchen', 'रसोई', 'Kitchen')),
    (RegExp(r'bedroom|बेडरूम|bed\s*room', caseSensitive: false), _t('Bedroom', 'बेडरूम', 'Bedroom')),
    (RegExp(r'living|\bhall\b|हॉल|drawing', caseSensitive: false), _t('Hall', 'हॉल', 'Hall')),
    (RegExp(r'roof|terrace|chhat|छत', caseSensitive: false), _t('Roof', 'छत', 'Chhat')),
    (RegExp(r'balcony|बालकनी', caseSensitive: false), _t('Balcony', 'बालकनी', 'Balcony')),
  ];
  static final _urgent = RegExp(r'urgent|emergency|asap|turant|तुरंत|abhi\b|अभी|immediately|जरूरी|zaroori|zaruri', caseSensitive: false);
  static final _soon = RegExp(r'today|\baaj\b|आज|\bkal\b|कल|tomorrow|jaldi|जल्दी|\bsoon\b', caseSensitive: false);
  static const _powerOff = 'Switch off the main power before starting';
  static final List<(RegExp, String)> _safety = [
    (RegExp(r'roof|terrace|chhat|छत|ladder|seedhi|सीढ़ी|सीढी|scaffold|balcony|बालकनी|at height|ऊंचाई|ऊँचाई|top floor', caseSensitive: false), 'Work at height - use a ladder or harness'),
    (RegExp(r'current|करंट|spark|चिंगारी|shock|open wire|खुला तार|short\s*circuit|शॉर्ट', caseSensitive: false), _powerOff),
    (RegExp(r'\bgas\b|गैस|cylinder|सिलेंडर', caseSensitive: false), 'Gas nearby - keep flames away'),
    (RegExp(r'crack|दरार|old building|पुरानी|puraani', caseSensitive: false), 'Old or cracked wall - check before drilling'),
  ];
  static const _safetyL10n = <String, List<String>>{
    'Work at height - use a ladder or harness': ['ऊंचाई पर काम - सीढ़ी या बेल्ट का इस्तेमाल करें', 'Unchai par kaam - seedhi ya belt use karein'],
    _powerOff: ['शुरू करने से पहले मेन बिजली बंद करें', 'Shuru karne se pehle main bijli band karein'],
    'Gas nearby - keep flames away': ['पास में गैस है - आग से दूर रहें', 'Paas mein gas hai - aag se door rahein'],
    'Old or cracked wall - check before drilling': ['पुरानी या फटी दीवार - ड्रिल करने से पहले जांच लें', 'Purani ya fati deewar - drill se pehle check karein'],
  };
  static const _materialL10n = <String, List<String>>{
    'pipe': ['पाइप', 'pipe'], 'fittings': ['फिटिंग', 'fittings'], 'tap': ['नल', 'nal'], 'bricks': ['ईंटें', 'eent'], 'cement': ['सीमेंट', 'cement'],
    'sand': ['रेत', 'ret'], 'tiles': ['टाइल', 'tiles'], 'tile adhesive': ['टाइल चिपकाने का मसाला', 'tile adhesive'], 'paint': ['पेंट', 'paint'],
    'putty': ['पुट्टी', 'putty'], 'wire': ['तार', 'taar'], 'switch': ['स्विच', 'switch'], 'socket': ['सॉकेट', 'socket'], 'fan': ['पंखा', 'pankha'],
    'lights': ['लाइट', 'lights'], 'mcb': ['एमसीबी', 'MCB'], 'plywood': ['प्लाईवुड', 'plywood'], 'hinges': ['कब्ज़े', 'kabze'], 'wood': ['लकड़ी', 'lakdi'],
    'waterproofing compound': ['वाटरप्रूफिंग केमिकल', 'waterproofing chemical'],
  };
  static final Map<String, Map<String, String>> _tradeL10n = {
    'mason': _t('Mason', 'राजमिस्त्री', 'Mistri'), 'plumber': _t('Plumber', 'प्लंबर', 'Plumber'),
    'electrician': _t('Electrician', 'इलेक्ट्रीशियन', 'Electrician'), 'carpenter': _t('Carpenter', 'कारपेंटर', 'Carpenter'),
    'painter': _t('Painter', 'पेंटर', 'Painter'), 'helper': _t('Helper', 'हेल्पर', 'Helper'),
  };
  static final _urgentWord = _t('Urgent.', 'जरूरी।', 'Zaroori.');

  // ---------------------------------------------------------------- quantities
  static String fmt(num n) => n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(1);

  /// "1 point" / "350 वर्ग फुट" / "2 din" (lang: en | hi | en_IN).
  static String qtyLabel(String key, num n, String lang) {
    final v = fmt(n), one = n == 1;
    if (lang == 'hi') {
      return switch (key) {
        'points' => '$v पॉइंट', 'sqft' => '$v वर्ग फुट', 'ft' => '$v फुट', 'days' => '$v दिन', _ => one ? '$v कमरा' : '$v कमरे'
      };
    }
    if (lang == 'en_IN') {
      return switch (key) {
        'points' => '$v point', 'sqft' => '$v sq ft', 'ft' => '$v ft', 'days' => '$v din', _ => one ? '$v kamra' : '$v kamre'
      };
    }
    return switch (key) {
      'points' => one ? '$v point' : '$v points', 'sqft' => '$v sq ft', 'ft' => '$v ft', 'days' => one ? '$v day' : '$v days', _ => one ? '$v room' : '$v rooms'
    };
  }

  /// Quantity chips in order points, sqft, ft, days, rooms.
  static List<String> chips(Map? details, String lang) {
    final q = cleanQuantities(details?['quantities']);
    return [for (final k in qtyKeys) if (q[k] != null) qtyLabel(k, q[k]!, lang)];
  }

  static String _qtyText(Map<String, num?> q, String lang) => chips({'quantities': q}, lang).join(' · ');

  static num? _numOf(String tok) {
    final t = tok.toLowerCase();
    return _numWords[t] ?? num.tryParse(t);
  }

  static Map<String, num?> extractQuantities(String text) {
    // electrical ratings ("16A socket", "6 amp") are not counts: drop them before looking for quantities
    final t = _ascii(text).toLowerCase().replaceAll(RegExp(r'\b\d+(?:\.\d+)?\s*(?:a|amps?|ampere|एम्पियर)(?![a-z])'), ' ');
    final out = <String, num?>{for (final k in qtyKeys) k: null};
    for (final k in qtyKeys) {
      final m = _q[k]!.firstMatch(t);
      final v = m == null ? null : _numOf(m.group(1)!);
      if (v != null && v > 0 && v <= _limits[k]!) out[k] = v == v.roundToDouble() ? v.toInt() : double.parse(v.toStringAsFixed(1));
    }
    return out;
  }

  static Map<String, num?> cleanQuantities(Object? q) {
    final out = <String, num?>{for (final k in qtyKeys) k: null};
    if (q is! Map) return out;
    for (final k in qtyKeys) {
      final raw = q[k];
      final v = raw is num ? raw : (raw is String ? num.tryParse(raw.replaceAll(',', '')) : null);
      if (v != null && v > 0 && v <= _limits[k]!) out[k] = v == v.roundToDouble() ? v.toInt() : double.parse(v.toStringAsFixed(1));
    }
    return out;
  }

  /// The quantities as text the price model understands ("2 days 900 sq ft 3 points"), put in FRONT of the description so
  /// they win over numbers parsed from the text (backend: `pricing.estimate_item(..., details)`). Painter rooms count as 350 sq ft each.
  static String pricingHint(Map? details) {
    if (details == null) return '';
    final q = cleanQuantities(details['quantities']);
    final parts = <String>[];
    if (q['days'] != null) parts.add('${fmt(q['days']!)} days');
    final sqft = q['sqft'] ?? (details['trade'] == 'painter' && q['rooms'] != null ? q['rooms']! * 350 : null);
    if (sqft != null) parts.add('${fmt(sqft)} sq ft');
    if (q['ft'] != null) parts.add('${fmt(q['ft']!)} ft');
    if (q['points'] != null) parts.add('${fmt(q['points']!)} points');
    final tasks = ((details['tasks'] as List?) ?? const []).whereType<String>().join('; ');
    return [...parts, if (tasks.isNotEmpty) tasks].join(' ');
  }

  // ---------------------------------------------------------------- the rule-based summariser
  static String _snippet(String text, [int n = 110]) {
    final t = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length <= n ? t : '${t.substring(0, n - 1).trimRight()}…';
  }

  /// `{summary: {en, hi, en_IN}, details, source: 'rules'}` for one work item.
  static Json summarize({required String trade, String text = '', String transcript = '', List<String> redactExtra = const []}) {
    final tr = _trades.contains(trade) ? trade : 'helper';
    final src = redact([text.trim(), transcript.trim()].where((s) => s.isNotEmpty).join(' '), redactExtra);
    final low = src.toLowerCase();
    final found = <_Task>[];
    final mats = <String>[];
    final seen = <String>{};
    for (final t in _tasks[tr]!) {
      if (t.skip.any(seen.contains)) continue;
      if (RegExp(t.rx, caseSensitive: false).hasMatch(low)) {
        seen.add(t.id);
        found.add(t);
        for (final m in t.mats) {
          if (!mats.contains(m)) mats.add(m);
        }
      }
    }
    final q = extractQuantities(low);
    if (tr == 'plumber' && q['points'] == null && seen.any(_plumbFixture.contains) && !_wholePipeline.hasMatch(low)) q['points'] = 1;
    Map<String, String>? place;
    for (final p in _places) {
      if (p.$1.hasMatch(low)) {
        place = p.$2;
        break;
      }
    }
    final urgency = _urgent.hasMatch(low) ? 'urgent' : (_soon.hasMatch(low) ? 'soon' : 'normal');
    final safety = [for (final s in _safety) if (s.$1.hasMatch(low)) s.$2];
    if (tr == 'electrician' && !safety.contains(_powerOff)) safety.add(_powerOff);
    final nq = q.values.where((v) => v != null).length;
    final conf = found.isEmpty ? 0.2 : (0.4 + 0.15 * found.length + 0.05 * nq).clamp(0.0, 0.8);
    final summary = <String, String>{};
    for (final lang in storedLangs) {
      final sep = lang == 'hi' ? ', ' : '; ', end = lang == 'hi' ? '।' : '.';
      String s;
      if (found.isNotEmpty) {
        final body = found.map((t) => t.labels[lang]!).join(sep);
        s = place != null ? '${place[lang]}: $body$end' : '${body[0].toUpperCase()}${body.substring(1)}$end';
      } else {
        s = src.isNotEmpty ? '${_tradeL10n[tr]![lang]}: ${_snippet(src)}' : _tradeL10n[tr]![lang]!;
        if (!(s.endsWith('.') || s.endsWith('।') || s.endsWith('…'))) s += end;
      }
      final qt = _qtyText(q, lang);
      if (qt.isNotEmpty) s += ' $qt$end';
      if (urgency == 'urgent') s += ' ${_urgentWord[lang]}';
      summary[lang] = s;
    }
    return {
      'summary': summary,
      'details': {
        'trade': tr, 'tasks': [for (final t in found) t.labels['en']!], 'quantities': q, 'materials_hint': mats, 'urgency': urgency,
        'safety': safety, 'confidence': double.parse(conf.toStringAsFixed(2)),
      },
      'source': 'rules',
    };
  }

  // ---------------------------------------------------------------- what the screens read
  static String _storedFor(String lang) {
    if (storedLangs.contains(lang)) return lang;
    return const {'mr', 'gu', 'pa', 'bn', 'or', 'as', 'hi'}.contains(lang) ? 'hi' : 'en';
  }

  static List<String> _loc(List l, Map<String, List<String>> table, String lang) {
    final xs = l.whereType<String>().toList();
    if (lang == 'en') return xs;
    final i = lang == 'hi' ? 0 : 1;
    return [for (final x in xs) table[x]?[i] ?? x];
  }

  /// The `ai` JSON for one demo work item (`it`: `{trade, lang, text: {lang: text}, transcript, ai_override?: {lang, text}}`).
  static Json forItem(Json it, String lang) {
    final t = (it['text'] as Map?)?.cast<String, dynamic>() ?? {};
    final own = it['lang'] as String?;
    final src = '${t[own] ?? (t.isEmpty ? '' : t.values.first) ?? ''}';
    final tr = (it['transcript'] as Map?)?.cast<String, dynamic>();
    var trs = tr == null || tr.isEmpty ? '' : '${tr[own] ?? tr.values.first ?? ''}';
    if (trs == src) trs = '';
    final res = summarize(trade: it['trade'] as String, text: src, transcript: trs);
    return buildView(res, (it['ai_override'] as Map?)?.cast<String, dynamic>(), lang);
  }

  /// [res] = [summarize] output; [override] = `{lang, text}` (the customer's correction, wins in every language).
  static Json buildView(Json res, Json? override, String lang) {
    final summ = (res['summary'] as Map).cast<String, String>();
    final ovText = ((override?['text'] as String?) ?? '').trim();
    final ov = ovText.isEmpty ? null : ovText;
    String pick(String l) => ov ?? summ[l] ?? summ['en']!;
    final sl = _storedFor(lang);
    final d = (res['details'] as Map).cast<String, dynamic>();
    return {
      'text': pick(sl), 'lang': ov != null ? (override!['lang'] ?? sl) : sl,
      'langs': {for (final l in storedLangs) l: pick(l)},
      'source': ov != null ? 'customer' : res['source'], 'edited': ov != null,
      'details': {
        'trade': d['trade'], 'tasks': d['tasks'], 'quantities': cleanQuantities(d['quantities']),
        'materials_hint': _loc((d['materials_hint'] as List?) ?? const [], _materialL10n, sl),
        'urgency': d['urgency'], 'safety': _loc((d['safety'] as List?) ?? const [], _safetyL10n, sl), 'confidence': d['confidence'],
      },
      'at': null,
    };
  }

  /// Preview before posting (`POST /customer/ai/summarize`).
  static Json preview({required String trade, String text = '', String transcript = '', required String lang}) =>
      {'available': true, ...buildView(summarize(trade: trade, text: text, transcript: transcript), null, lang)};

  // ---------------------------------------------------------------- helpers for the widgets
  /// The summary text in the language the viewer's UI uses: Hinglish picks `langs.en_IN` (the API only knows `hi`).
  static String textFor(Json ai, String uiLang) {
    final langs = (ai['langs'] as Map?)?.cast<String, dynamic>();
    if (uiLang == 'en_IN' && ai['edited'] != true && langs?['en_IN'] is String) return langs!['en_IN'] as String;
    return '${ai['text'] ?? ''}';
  }

  /// Language of [textFor] (for text-to-speech and the chip labels).
  static String langFor(Json ai, String uiLang) {
    final langs = (ai['langs'] as Map?)?.cast<String, dynamic>();
    if (uiLang == 'en_IN' && ai['edited'] != true && langs?['en_IN'] is String) return 'en_IN';
    return '${ai['lang'] ?? 'en'}';
  }
}

class _Task {
  _Task(this.id, this.rx, this.labels, this.mats, {this.skip = const []});
  final String id, rx;
  final Map<String, String> labels;
  final List<String> mats, skip;
}
