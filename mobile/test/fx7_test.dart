import 'package:buildcrew/core/location.dart';
import 'package:buildcrew/core/routing.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/maps.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:buildcrew/widgets/travel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// fx7: the ride to the job before hiring (road route or straight-line estimate, Directions to the approximate area)
/// and the Post-a-job map that must centre on the captured location without being touched.
Widget _app(Widget home, {String lang = 'en'}) => MaterialApp(
      locale: Locale(lang),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: home,
    );

const _job = {'lat': 18.50741, 'lng': 73.80772, 'distance_km': 4.0, 'my_home': {'lat': 18.52, 'lng': 73.85}};

void main() {
  setUp(() {
    AppImage.allowNetwork = false;
    LocationService.last = null;
    RouteService.instance.clear();
    RouteService.httpGet = null;
    launchOverride = null;
  });

  test('approximate area: rounded to ~110 m, directions on a two-wheeler', () {
    expect(approxArea(18.50741, 73.80772), (18.507, 73.808));
    final u = directionsUri(18.50741, 73.80772);
    expect(u.toString(), 'https://www.google.com/maps/dir/?api=1&destination=18.507,73.808&travelmode=two-wheeler');
  });

  test('straight-line estimate: x1.3 road factor at 20 km/h, marked approximate', () {
    final e = TravelEstimate.straight(10);
    expect(e.km, closeTo(13, 0.001));
    expect(e.minutes, 39);
    expect(e.approx, isTrue);
    expect(e.kmText(), '~13.0');
    expect(TravelEstimate.straight(0.01).minutes, 1, reason: 'never 0 min');
  });

  test('road route: router distance and time, not approximate', () {
    final r = RoadRoute([(18.52, 73.85), (18.507, 73.808)], meters: 6200, seconds: 1050);
    final e = TravelEstimate.fromRoute(r);
    expect(e.kmText(), '6.2');
    expect(e.minutes, 18);
    expect(e.approx, isFalse);
  });

  test('origin: GPS off -> his home from the server; nothing known -> server distance', () {
    final q = quickTravel(_job)!;
    expect(q.fromHome, isTrue);
    expect(q.approx, isTrue);
    expect(q.km, greaterThan(3));
    final noHome = quickTravel({'lat': 18.5, 'lng': 73.8, 'distance_km': 4.0})!;
    expect(noHome.km, closeTo(5.2, 0.001));
    expect(quickTravel(const {'lat': 18.5, 'lng': 73.8}), isNull);
  });

  test('fetchTravel uses the routing service to the approximate area (no real network in tests)', () async {
    String? asked;
    RouteService.httpGet = (url) async {
      asked = url;
      return {
        'routes': [
          {
            'distance': 6200.0,
            'duration': 1080.0,
            'geometry': {
              'coordinates': [
                [73.85, 18.52],
                [73.83, 18.51],
                [73.808, 18.507],
              ]
            }
          }
        ]
      };
    };
    final e = (await fetchTravel(_job))!;
    expect(asked, contains('73.808,18.507'), reason: 'routed to the area centre, not the exact door');
    expect((e.kmText(), e.minutes, e.approx), ('6.2', 18, false));
    expect(e.route!.points.length, 3);
    expect(quickTravel(_job)!.approx, isFalse, reason: 'cached for the next build');
  });

  test('fetchTravel offline: null (the straight-line estimate stays)', () async {
    expect(await fetchTravel(_job), isNull);
  });

  testWidgets('travel line words in en and hi', (t) async {
    await t.pumpWidget(_app(const Scaffold(body: TravelLine(estimate: TravelEstimate(km: 6.2, minutes: 18, approx: false)))));
    final l = L.of(t.element(find.byType(TravelLine)));
    expect(l.fxRouteBike('6.2', 18), '6.2 km · about 18 min by bike');
    expect(find.textContaining('6.2 km · about 18 min by bike'), findsOneWidget);
    await t.pumpWidget(_app(const Scaffold(body: TravelLine(estimate: TravelEstimate(km: 6.2, minutes: 18, approx: true, fromHome: true))), lang: 'hi'));
    final h = L.of(t.element(find.byType(TravelLine)));
    expect(find.textContaining(h.fxRouteBike('~6.2', 18)), findsOneWidget);
    expect(find.textContaining(h.fxRouteFromHome), findsOneWidget);
  });

  testWidgets('Directions opens the maps URL; a failure shows a short message', (t) async {
    Uri? opened;
    launchOverride = (u) async {
      opened = u;
      return false;
    };
    await t.pumpWidget(_app(Scaffold(
      body: SizedBox(
        height: 300,
        child: Builder(
          builder: (c) => JobMap(lat: 18.50741, lng: 73.80772, me: (18.52, 73.85), route: const [(18.52, 73.85), (18.507, 73.808)],
              onDirections: () => openAreaDirections(c, 18.50741, 73.80772)),
        ),
      ),
    )));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('mapDirections')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('mapDirections')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(opened.toString(), contains('travelmode=two-wheeler'));
    expect(find.byKey(const ValueKey('mapsFailed')), findsOneWidget);
    expect(t.getSize(find.byKey(const ValueKey('mapDirections'))).height, greaterThanOrEqualTo(48));
  });

  testWidgets('Post a job map: a location captured before the map is ready is centred at street zoom, no tap needed', (t) async {
    final key = GlobalKey<LocationPickerState>();
    var initial = const LatLng(20.59, 78.96);
    late StateSetter set;
    await t.pumpWidget(_app(Scaffold(
      body: StatefulBuilder(builder: (c, s) {
        set = s;
        return ListView(children: [LocationPicker(key: key, initial: initial, initialZoom: 4.5, onChanged: (_) {})]);
      }),
    )));
    // GPS answers in the same frame the step opens (before onMapReady)
    key.currentState!.moveTo(const LatLng(18.5074, 73.8077));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(key.currentState!.ready, isTrue);
    var cam = key.currentState!.camera;
    expect(cam.$1, closeTo(18.5074, 1e-4));
    expect(cam.$2, closeTo(73.8077, 1e-4));
    expect(cam.$3, LocationPickerState.focusZoom);
    // captured again from outside (the parent passes a new initial): it re-centres by itself
    set(() => initial = const LatLng(18.53, 73.86));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    cam = key.currentState!.camera;
    expect(cam.$1, closeTo(18.53, 1e-4));
    expect(cam.$2, closeTo(73.86, 1e-4));
  });
}
