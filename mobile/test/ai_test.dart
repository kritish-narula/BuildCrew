import 'package:buildcrew/core/ai_summary.dart';
import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/ai_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AI job summary: the on-device rule summariser (mirror of backend services/ai.py), the demo fields on seeded + new jobs, the quantities
/// that feed the price estimate, and the review / worker cards.
const _priya = '9100000001';
const _ramesh = '9200000001';

late DemoApi api;

Future<void> signInAs(String phone) async {
  await api.verifyOtp(phone, '123456', role: phone.startsWith('91') ? 'customer' : 'worker', lang: 'en');
}

String _day(int n) {
  final d = DateTime.now().add(Duration(days: n));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Json _body(String trade, String text, {String lang = 'en', String? summary}) => {
      'location_lat': 18.5074,
      'location_lng': 73.8077,
      'address_text': 'Plot 12, Kothrud, Pune',
      'city': 'Pune',
      'locality': 'Kothrud',
      'start_date': _day(1),
      'scheduled_for': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      'time_slot': 'exact',
      'work_items': [
        {
          'trade': trade,
          'description_language': lang,
          'text_description': text,
          'photo_keys': ['photos/a_1.jpg', 'photos/a_2.jpg'],
          'transcript': null,
          'audio_key': null,
          if (summary != null) ...{'ai_summary_text': summary, 'ai_summary_lang': lang},
        }
      ],
    };

Widget _app(Widget home, {String lang = 'en', double textScale = 1.0}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      locale: Locale(lang),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      builder: textScale == 1.0 ? null : (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
      home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: home)),
    );

Future<void> _pump(WidgetTester t, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

class _NoAiApi extends DemoApi {
  _NoAiApi({this.fail = false});
  final bool fail;
  @override
  Future<Json> aiSummarize({required String trade, required String text, String? lang, String? audioKey, String? transcript, List<String> photoKeys = const []}) async {
    if (fail) throw ApiException('network', '');
    return {'available': false};
  }
}

void main() {
  test('amp ratings are not counted as points', () {
    expect(AiSummary.extractQuantities('add 4 new 16A sockets')['points'], 4);
    expect(AiSummary.extractQuantities('4 नए 16A सॉकेट')['points'], 4);
    expect(AiSummary.extractQuantities('one 32 amp MCB')['points'], isNull);
  });

  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = DemoApi()..language = 'en';
  });

  group('rule summariser', () {
    test('Hinglish plumber example: tap + pipe, one point', () {
      final r = AiSummary.summarize(trade: 'plumber', text: 'bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai');
      final s = (r['summary'] as Map).cast<String, String>();
      expect(s['en'], 'Bathroom: tap leaking; replace pipe. 1 point.');
      expect(s['hi'], 'बाथरूम: नल टपक रहा है, पाइप बदलनी है। 1 पॉइंट।');
      expect(s['en_IN'], contains('nal tapak raha hai'));
      final d = (r['details'] as Map).cast<String, dynamic>();
      expect((d['quantities'] as Map)['points'], 1);
      expect(d['tasks'], ['tap leaking', 'replace pipe']);
      expect(d['urgency'], 'normal');
      expect(r['source'], 'rules');
    });

    test('Hindi with Devanagari digits and number words: points, days, urgency, safety', () {
      final r = AiSummary.summarize(trade: 'electrician', text: 'रसोई में ३ सॉकेट और दो पंखे लगाने हैं, 2 दिन का काम, जल्दी');
      final d = (r['details'] as Map).cast<String, dynamic>();
      final q = (d['quantities'] as Map);
      expect(q['points'], 3);
      expect(q['days'], 2);
      expect(d['urgency'], 'soon');
      expect(d['safety'], contains('Switch off the main power before starting'));
      expect((r['summary'] as Map)['hi'], allOf(startsWith('रसोई:'), contains('3 पॉइंट')));
    });

    test('English painter and mason units, "5 ft height" is not work at height', () {
      final p = (AiSummary.summarize(trade: 'painter', text: 'Paint 2 rooms, about 900 sq ft in total, 4 days. Urgent please')['details'] as Map);
      expect(p['quantities'], {'points': null, 'sqft': 900, 'ft': null, 'days': 4, 'rooms': 2});
      expect(p['urgency'], 'urgent');
      final m = (AiSummary.summarize(trade: 'mason', text: 'Compound wall 40 ft, 5 ft height')['details'] as Map);
      expect((m['quantities'] as Map)['ft'], 40);
      expect((m['quantities'] as Map)['sqft'], isNull);
      expect(m['safety'], isEmpty);
      expect(m['materials_hint'], contains('bricks'));
    });

    test('whole-flat pipeline work is not one point; unknown text still summarises', () {
      final a = (AiSummary.summarize(trade: 'plumber', text: 'Full flat pipeline replacement, old pipes')['details'] as Map);
      expect((a['quantities'] as Map)['points'], isNull);
      final u = AiSummary.summarize(trade: 'helper', text: 'kuch kaam hai');
      expect((u['summary'] as Map)['en'], startsWith('Helper:'));
      expect(((u['details'] as Map)['confidence'] as num) <= 0.3, isTrue);
    });

    test('redact strips phone numbers (any spacing, Devanagari digits), e-mails and the address', () {
      final t = AiSummary.redact('call 98765 43210 or +91-98765-43210 or 9876543210, 350 sq ft, pin 411038, Flat 12 Green Park Society', ['Flat 12 Green Park Society']);
      expect(t, isNot(contains('98765')));
      expect(t, isNot(contains('411038')));
      expect(t, isNot(contains('Green Park')));
      expect(t, contains('350 sq ft'));
      expect(AiSummary.redact('mail a.b@x.com, ९८७६५४३२१०'), 'mail [hidden], [hidden]');
    });

    test('quantities go into the price model: the AI hint wins over a vague description', () {
      final hint = AiSummary.pricingHint({'trade': 'painter', 'quantities': {'sqft': 900}, 'tasks': ['wall painting']});
      final plain = DemoPricing.estimateItem('painter', 'दीवारों पर रंग करवाना है', 'Pune');
      final withQ = DemoPricing.estimateItem('painter', '$hint दीवारों पर रंग करवाना है', 'Pune');
      expect(plain['basis'], '750 sq ft');
      expect(withQ['basis'], '900 sq ft');
      expect(withQ['median_inr'] as num, greaterThan(plain['median_inr'] as num));
      // rooms count as 350 sq ft each (painter only)
      expect(DemoPricing.estimateItem('painter', AiSummary.pricingHint({'trade': 'painter', 'quantities': {'rooms': 2}}), 'Pune')['basis'], '700 sq ft');
      // a Hindi tap leak is a small fix even with the inferred "1 point"
      final h = (AiSummary.summarize(trade: 'plumber', text: 'नल टपक रहा है')['details'] as Map).cast<String, dynamic>();
      expect(DemoPricing.estimateItem('plumber', '${AiSummary.pricingHint(h)} नल टपक रहा है', 'Pune')['basis'], 'small fix');
    });

    test('view: customer correction wins in every language; other languages fall back to hi / en', () {
      final res = AiSummary.summarize(trade: 'plumber', text: 'pipe badalna hai');
      final v = AiSummary.buildView(res, {'lang': 'en', 'text': 'Only the pipe'}, 'hi');
      expect(v['edited'], isTrue);
      expect(v['source'], 'customer');
      expect(v['text'], 'Only the pipe');
      expect((v['langs'] as Map).values.toSet(), {'Only the pipe'});
      expect(AiSummary.buildView(res, null, 'mr')['lang'], 'hi');
      expect(AiSummary.buildView(res, null, 'ta')['lang'], 'en');
      expect(AiSummary.textFor(AiSummary.buildView(res, null, 'hi'), 'en_IN'), (AiSummary.buildView(res, null, 'en_IN')['langs'] as Map)['en_IN']);
      expect(AiSummary.buildView(res, null, 'hi')['details']['materials_hint'], ['पाइप', 'फिटिंग']);
    });
  });

  group('demo api', () {
    test('seeded jobs have the same ai fields in the worker feed, worker detail and customer detail', () async {
      await signInAs(_ramesh);
      final feed = await api.workerFeed();
      expect(feed, isNotEmpty);
      for (final r in feed.where((r) => r['kind'] != 'team')) {
        expect(r['ai'], isA<Map>(), reason: 'feed card ${r['id']}');
        expect((r['ai'] as Map)['text'], isNotEmpty);
      }
      final j = await api.workerJob('j1');
      final ai = ((j['work_items'] as List).first as Map)['ai'] as Map;
      expect(ai['text'], 'Bathroom: tap leaking; replace pipe. 1 point.');
      expect(ai['lang'], 'en');
      expect(ai['source'], 'rules');
      expect((ai['details'] as Map)['quantities']['points'], 1);
      expect((ai['langs'] as Map).keys.toSet(), {'en', 'hi', 'en_IN'});
      api.language = 'hi';
      expect((((await api.workerJob('j1'))['work_items'] as List).first as Map)['ai']['text'], 'बाथरूम: नल टपक रहा है, पाइप बदलनी है। 1 पॉइंट।');
    });

    test('a new job gets its summary at once; the customer can correct it and clear the correction', () async {
      await signInAs(_priya);
      final id = (await api.createJob(_body('plumber', 'bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai. Kal subah aa jaana.', lang: 'hi')))['id'] as String;
      var item = ((await api.customerJob(id))['work_items'] as List).first as Map;
      expect(item['ai']['text'], contains('tap leaking'));
      expect(item['ai']['edited'], isFalse);
      final r = await api.setJobSummary(id, item['id'] as String, 'Sirf tap theek karna hai 98765 43210', lang: 'hi');
      expect(r['ai']['edited'], isTrue);
      expect(r['ai']['text'], 'Sirf tap theek karna hai [hidden]');
      await signInAs(_ramesh);
      item = ((await api.workerJob(id))['work_items'] as List).first as Map;
      expect(item['ai']['source'], 'customer');
      expect(item['ai']['details']['quantities']['points'], 1); // details stay AI-made, the wording is the customer's
      await signInAs(_priya);
      final cleared = await api.setJobSummary(id, item['id'] as String, '');
      expect(cleared['ai']['edited'], isFalse);
      // editing the description drops the old correction (the work changed)
      await api.setJobSummary(id, item['id'] as String, 'Mera shabd');
      await api.editJob(id, {
        'work_items': [
          {'id': item['id'], 'text_description': 'Replace the kitchen tap and fix 3 sockets near the sink, about 2 days of work.', 'description_language': 'en'}
        ]
      });
      final after = ((await api.customerJob(id))['work_items'] as List).first as Map;
      expect(after['ai']['edited'], isFalse);
      expect(after['ai']['details']['quantities']['days'], 2);
    });

    test('a correction posted with the job is kept', () async {
      await signInAs(_priya);
      final id = (await api.createJob(_body('plumber', 'Replace the bathroom tap and the pipe under the sink, about 1 point of work.', summary: 'Tap + pipe, 1 point')))['id'] as String;
      final item = ((await api.customerJob(id))['work_items'] as List).first as Map;
      expect(item['ai']['text'], 'Tap + pipe, 1 point');
      expect(item['ai']['edited'], isTrue);
    });

    test('preview before posting', () async {
      await signInAs(_priya);
      final p = await api.aiSummarize(trade: 'painter', text: 'Paint the living room, 350 sq ft, 2 days', lang: 'en');
      expect(p['available'], isTrue);
      expect(p['text'], 'Hall: wall painting. 350 sq ft · 2 days.');
      expect(AiSummary.chips(p['details'] as Map, 'en'), ['350 sq ft', '2 days']);
    });
  });

  group('widgets', () {
    testWidgets('worker summary card: text, chips, materials, caption and a speaker, in English and Hindi', (t) async {
      final ai = AiSummary.summarize(trade: 'plumber', text: 'bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai');
      for (final (lang, text, chip) in const [
        ('en', 'Bathroom: tap leaking; replace pipe. 1 point.', '1 point'),
        ('hi', 'बाथरूम: नल टपक रहा है, पाइप बदलनी है। 1 पॉइंट।', '1 पॉइंट'),
      ]) {
        await t.pumpWidget(_app(AiSummaryCard(ai: AiSummary.buildView(ai, null, lang), uiLang: lang), lang: lang));
        await t.pump();
        final l = L.of(t.element(find.byType(AiSummaryCard)));
        expect(find.text(l.aiJobSummary), findsOneWidget);
        expect(find.text(text), findsOneWidget);
        expect(find.text(chip), findsOneWidget);
        expect(find.text(l.aiCaption), findsOneWidget);
        expect(find.text(l.aiMaterials(lang == 'hi' ? 'पाइप, फिटिंग' : 'pipe, fittings')), findsOneWidget);
        expect(find.byIcon(Icons.volume_up_rounded), findsOneWidget);
        expect(find.byKey(const ValueKey('aiEditBtn')), findsNothing); // workers cannot edit
      }
    });

    testWidgets('summary card at 320dp and 1.3x text does not overflow', (t) async {
      t.view.physicalSize = const Size(320 * 3, 640 * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final ai = AiSummary.summarize(trade: 'electrician', text: 'रसोई में 3 सॉकेट और 2 पंखे लगाने हैं, 2 दिन का काम, तुरंत, छत पर भी तार है, 40 फुट');
      await t.pumpWidget(_app(AiSummaryCard(ai: AiSummary.buildView(ai, null, 'hi'), uiLang: 'hi', index: 2), lang: 'hi', textScale: 1.3));
      await t.pump();
      expect(t.takeException(), isNull);
    });

    testWidgets('review card: shimmer, then the summary; Edit -> Save keeps the customer wording; reset goes back', (t) async {
      String? got = 'unset';
      await t.pumpWidget(_app(AiReviewCard(
        api: api,
        trade: 'plumber',
        text: 'Replace the bathroom tap and the pipe under the sink, about 1 point of work.',
        lang: 'en',
        uiLang: 'en',
        onOverride: (v) => got = v,
      )));
      await t.pump();
      expect(find.byKey(const ValueKey('aiLoading')), findsOneWidget);
      await _pump(t);
      expect(find.byKey(const ValueKey('aiLoading')), findsNothing);
      expect(find.text('Workers will see'), findsOneWidget);
      expect(find.byKey(const ValueKey('aiSummaryText')), findsOneWidget);
      expect(find.text('1 point'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('aiEditBtn')));
      await t.pump();
      await t.enterText(find.byKey(const ValueKey('aiEditField')), 'Only fix the tap');
      await t.tap(find.byKey(const ValueKey('aiSaveBtn')));
      await t.pump();
      expect(got, 'Only fix the tap');
      expect(find.text('Only fix the tap'), findsOneWidget);
      expect(find.text('Edited by you'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('aiResetBtn')));
      await t.pump();
      expect(got, isNull);
      expect(find.text('Only fix the tap'), findsNothing);
    });

    for (final fail in [false, true]) {
      testWidgets('review card is silent when the summary is unavailable (${fail ? 'error' : 'available: false'})', (t) async {
        await t.pumpWidget(_app(AiReviewCard(api: _NoAiApi(fail: fail), trade: 'plumber', text: 'Tap leaking in the bathroom for two days now.', lang: 'en', uiLang: 'en', onOverride: (_) {})));
        await _pump(t);
        expect(find.byKey(const ValueKey('aiReview')), findsNothing);
        expect(find.byKey(const ValueKey('aiLoading')), findsNothing);
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('feed card summary and chips', (t) async {
      final ai = AiSummary.buildView(AiSummary.summarize(trade: 'painter', text: 'Paint 2 rooms, 700 sq ft, 3 days'), null, 'en');
      await t.pumpWidget(_app(AiCardSummary(ai: ai, uiLang: 'en')));
      await t.pump();
      expect(find.text('Hall: wall painting. 700 sq ft · 3 days · 2 rooms.'), findsNothing); // "Paint 2 rooms" has no place word
      expect(find.text('Wall painting. 700 sq ft · 3 days · 2 rooms.'), findsOneWidget);
      expect(find.text('700 sq ft'), findsOneWidget);
    });
  });
}
