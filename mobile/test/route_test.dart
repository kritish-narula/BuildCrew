import 'package:buildcrew/core/routing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // An L-shaped "road": 0.01° north, then 0.01° east (≈ 1.1 km each leg at 12°N is close enough).
  final route = RoadRoute([(12.00, 77.00), (12.01, 77.00), (12.01, 77.01)], seconds: 600);

  test('snap puts an off-road point onto the road and reports distance along it', () {
    final s = route.snap(12.005, 77.0004); // ~44 m east of the first leg's middle
    expect(s.point.$2, closeTo(77.00, 1e-6));
    expect(s.along, closeTo(route.cum[1] / 2, 5));
    expect(s.offMeters, greaterThan(30));
    expect(s.offMeters, lessThan(60));
  });

  test('upTo / from split the route at the snapped point', () {
    final along = route.cum[1] + 100;
    final done = route.upTo(along), left = route.from(along);
    expect(done.first, (12.00, 77.00));
    expect(left.last, (12.01, 77.01));
    expect(done.last, left.first);
  });

  test('at(fraction) walks along the road, not the straight line', () {
    final mid = route.at(0.5);
    expect(mid.$2, closeTo(77.00, 1e-3)); // still on the first leg (or its corner), never cutting across
    expect(route.at(0).$1, 12.00);
    expect(route.at(1).$2, 77.01);
  });

  test('json round-trip keeps shape, distance and time', () {
    final back = RoadRoute.fromJson(route.toJson())!;
    expect(back.points.length, 3);
    expect(back.meters, closeTo(route.meters, 1));
    expect(back.seconds, 600);
    expect(RoadRoute.fromJson({'points': []}), isNull);
  });

  test('OSRM response parsing + cache + straight-line fallback', () async {
    var calls = 0;
    RouteService.httpGet = (url) async {
      calls++;
      expect(url, contains('/route/v1/driving/77.0,12.0;77.01,12.01'));
      return {
        'routes': [
          {'distance': 2400.0, 'duration': 540.0, 'geometry': {'coordinates': [[77.0, 12.0], [77.0, 12.01], [77.01, 12.01]]}}
        ]
      };
    };
    addTearDown(() => RouteService.httpGet = null);
    RouteService.instance.clear();
    final r = await RouteService.instance.fetch(12.0, 77.0, 12.01, 77.01);
    expect(r!.meters, 2400);
    expect(r.points.first, (12.0, 77.0));
    await RouteService.instance.fetch(12.00001, 77.00001, 12.01, 77.01); // within ~50 m: cached
    expect(calls, 1);

    RouteService.instance.clear();
    RouteService.httpGet = (_) async => throw Exception('offline');
    expect(await RouteService.instance.fetch(12.0, 77.0, 12.01, 77.01), isNull);
  });

  test('no network switch -> null without any request', () async {
    RouteService.instance.clear();
    RouteService.allowNetwork = false;
    expect(await RouteService.instance.fetch(1.0, 2.0, 3.0, 4.0), isNull);
  });
}
