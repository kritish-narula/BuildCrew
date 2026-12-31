import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../widgets/media.dart' show AppImage;
import 'config.dart';

typedef LatLngPair = (double lat, double lng);

/// A driving route: ordered road points plus road distance / time. Pure Dart (no map types).
class RoadRoute {
  RoadRoute(this.points, {double? meters, this.seconds}) : assert(points.length >= 2) {
    var acc = 0.0;
    final c = <double>[0];
    for (var i = 1; i < points.length; i++) {
      acc += _m(points[i - 1], points[i]);
      c.add(acc);
    }
    cum = c;
    this.meters = meters ?? acc;
  }

  final List<LatLngPair> points;
  late final List<double> cum; // cumulative metres along [points]
  late final double meters; // road distance reported by the router (or computed)
  final double? seconds; // driving time reported by the router, if any

  double get length => cum.last;

  static double _m(LatLngPair a, LatLngPair b) {
    const r = 6371000.0;
    final dLat = (b.$1 - a.$1) * math.pi / 180;
    final dLng = (b.$2 - a.$2) * math.pi / 180;
    final la1 = a.$1 * math.pi / 180, la2 = b.$1 * math.pi / 180;
    final h = math.pow(math.sin(dLat / 2), 2) + math.cos(la1) * math.cos(la2) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(h.toDouble()));
  }

  /// Point at [meters] along the route (clamped).
  LatLngPair pointAt(double meters) {
    final d = meters.clamp(0.0, length).toDouble();
    var i = 1;
    while (i < cum.length - 1 && cum[i] < d) {
      i++;
    }
    final seg = cum[i] - cum[i - 1];
    final t = seg <= 0 ? 0.0 : (d - cum[i - 1]) / seg;
    final a = points[i - 1], b = points[i];
    return (a.$1 + (b.$1 - a.$1) * t, a.$2 + (b.$2 - a.$2) * t);
  }

  /// Point at [fraction] (0..1) of the route length.
  LatLngPair at(double fraction) => pointAt(length * fraction.clamp(0.0, 1.0));

  /// Nearest point ON the route to a position: where along it, and how far off the road we were.
  ({double along, LatLngPair point, double offMeters}) snap(double lat, double lng) {
    var best = double.infinity, bestAlong = 0.0;
    LatLngPair bestPt = points.first;
    final cosLat = math.cos(lat * math.pi / 180);
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      // local flat projection (fine for segments of tens of metres)
      final ax = a.$2 * cosLat, ay = a.$1, bx = b.$2 * cosLat, by = b.$1, px = lng * cosLat, py = lat;
      final dx = bx - ax, dy = by - ay;
      final l2 = dx * dx + dy * dy;
      final t = l2 == 0 ? 0.0 : (((px - ax) * dx + (py - ay) * dy) / l2).clamp(0.0, 1.0);
      final q = (a.$1 + (b.$1 - a.$1) * t, a.$2 + (b.$2 - a.$2) * t);
      final dist = _m((lat, lng), q);
      if (dist < best) {
        best = dist;
        bestPt = q;
        bestAlong = cum[i - 1] + (cum[i] - cum[i - 1]) * t;
      }
    }
    return (along: bestAlong, point: bestPt, offMeters: best);
  }

  /// Route points from the start up to [along] metres (ends exactly at that point).
  List<LatLngPair> upTo(double along) {
    final d = along.clamp(0.0, length).toDouble();
    final out = <LatLngPair>[];
    for (var i = 0; i < points.length && cum[i] < d; i++) {
      out.add(points[i]);
    }
    out.add(pointAt(d));
    return out;
  }

  /// Route points from [along] metres to the end (starts exactly at that point).
  List<LatLngPair> from(double along) {
    final d = along.clamp(0.0, length).toDouble();
    final out = <LatLngPair>[pointAt(d)];
    for (var i = 0; i < points.length; i++) {
      if (cum[i] > d) out.add(points[i]);
    }
    return out;
  }

  /// Compact JSON for the demo store ([[lat,lng],…] rounded to 5 dp, thinned to ≤ [maxPoints]).
  Map<String, dynamic> toJson({int maxPoints = 400}) {
    final step = points.length <= maxPoints ? 1 : (points.length / maxPoints).ceil();
    final pts = <List<double>>[];
    for (var i = 0; i < points.length; i += step) {
      pts.add([_r5(points[i].$1), _r5(points[i].$2)]);
    }
    final last = points.last;
    if (pts.last[0] != _r5(last.$1) || pts.last[1] != _r5(last.$2)) pts.add([_r5(last.$1), _r5(last.$2)]);
    return {'points': pts, 'meters': meters, 'seconds': seconds};
  }

  static double _r5(double v) => (v * 1e5).round() / 1e5;

  static RoadRoute? fromJson(Object? j) {
    if (j is! Map) return null;
    final raw = j['points'];
    if (raw is! List || raw.length < 2) return null;
    try {
      return RoadRoute([for (final p in raw) ((p[0] as num).toDouble(), (p[1] as num).toDouble())],
          meters: (j['meters'] as num?)?.toDouble(), seconds: (j['seconds'] as num?)?.toDouble());
    } catch (_) {
      return null;
    }
  }
}

/// Driving routes from an OSRM server ([AppConfig.routingUrl]). Cached in memory per (from, to) rounded to ~50 m.
/// Returns null (callers draw a straight line) when offline, slow (> 6 s), or in tests.
class RouteService {
  RouteService._();
  static final instance = RouteService._();

  static bool? _allow;

  /// Tests (and screenshots) never hit the network; follows [AppImage.allowNetwork] unless set explicitly.
  static bool get allowNetwork => _allow ?? AppImage.allowNetwork;
  static set allowNetwork(bool v) => _allow = v;

  /// Test hook: replaces the HTTP call (receives the full URL, returns the decoded JSON).
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String url)? httpGet;

  final _cache = <String, RoadRoute>{};
  final _inflight = <String, Future<RoadRoute?>>{};
  final _failedAt = <String, DateTime>{};
  Dio? _dio;

  @visibleForTesting
  void clear() {
    _cache.clear();
    _inflight.clear();
    _failedAt.clear();
  }

  static double _q(double v) => (v * 2000).round() / 2000; // 0.0005° ≈ 55 m

  static String keyFor(double fLat, double fLng, double tLat, double tLng) => '${_q(fLat)},${_q(fLng)}>${_q(tLat)},${_q(tLng)}';

  /// Already-fetched route, if any (no network).
  RoadRoute? cached(double fLat, double fLng, double tLat, double tLng) => _cache[keyFor(fLat, fLng, tLat, tLng)];

  Future<RoadRoute?> fetch(double fLat, double fLng, double tLat, double tLng) {
    final key = keyFor(fLat, fLng, tLat, tLng);
    final hit = _cache[key];
    if (hit != null) return Future.value(hit);
    if (!allowNetwork && httpGet == null) return Future.value(null);
    final failed = _failedAt[key];
    if (failed != null && DateTime.now().difference(failed) < const Duration(seconds: 60)) return Future.value(null);
    // fx7: the callback must not RETURN the removed future - `whenComplete` waits for a returned future, and that future
    // was this very one, so every uncached fetch used to hang forever (the CI timeout found it).
    return _inflight[key] ??= _load(key, fLat, fLng, tLat, tLng).whenComplete(() {
      _inflight.remove(key);
    });
  }

  Future<RoadRoute?> _load(String key, double fLat, double fLng, double tLat, double tLng) async {
    try {
      final url = '${AppConfig.routingUrl}/route/v1/driving/$fLng,$fLat;$tLng,$tLat?overview=full&geometries=geojson';
      final Map<String, dynamic>? body;
      if (httpGet != null) {
        body = await httpGet!(url);
      } else {
        _dio ??= Dio(BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6)));
        final r = await _dio!.get<Map<String, dynamic>>(url).timeout(const Duration(seconds: 7));
        body = r.data;
      }
      final route = parse(body);
      if (route == null) {
        _failedAt[key] = DateTime.now();
        return null;
      }
      return _cache[key] = route;
    } catch (_) {
      _failedAt[key] = DateTime.now();
      return null;
    }
  }

  /// OSRM `routes[0]` → [RoadRoute]; null if the answer has no usable geometry.
  @visibleForTesting
  static RoadRoute? parse(Map<String, dynamic>? body) {
    final routes = body?['routes'];
    if (routes is! List || routes.isEmpty) return null;
    final r = routes.first as Map;
    final coords = (r['geometry'] as Map?)?['coordinates'];
    if (coords is! List || coords.length < 2) return null;
    return RoadRoute([for (final c in coords) ((c[1] as num).toDouble(), (c[0] as num).toDouble())],
        meters: (r['distance'] as num?)?.toDouble(), seconds: (r['duration'] as num?)?.toDouble());
  }
}
