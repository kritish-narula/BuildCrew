import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/location.dart';
import '../core/routing.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';

/// fx7 (owner): before he is hired the worker should see how far the job really is and how long the ride takes, so he
/// can price the travel in - "🛵 6.2 km · about 18 min by bike", the route on the map to the job's APPROXIMATE area
/// (the exact address still comes only after hiring) and a Directions button for Google Maps / the maps app.

/// Typical city speed on a two-wheeler when the router gives no time (km/h), and the road / straight-line factor used
/// when there is no road route (offline, tests, router down).
const bikeKmh = 20.0;
const roadFactor = 1.3;

/// Where the worker starts: his GPS fix if known, else his home / base from the server (`my_home`), else null.
(double, double, bool)? travelOrigin(Json job) {
  final p = LocationService.last;
  if (p != null) return (p.latitude, p.longitude, false);
  final h = job['my_home'];
  if (h is Map && h['lat'] is num && h['lng'] is num) return ((h['lat'] as num).toDouble(), (h['lng'] as num).toDouble(), true);
  return null;
}

/// The job's approximate area centre: the job point rounded to 3 decimals (~110 m), never the exact door.
(double, double) approxArea(double lat, double lng) => ((lat * 1000).round() / 1000, (lng * 1000).round() / 1000);

/// Road distance + ride time. [approx] = estimated from the straight line (shown with "~").
class TravelEstimate {
  const TravelEstimate({required this.km, required this.minutes, required this.approx, this.route, this.fromHome = false});
  final double km;
  final int minutes;
  final bool approx;
  final RoadRoute? route;
  final bool fromHome;

  /// From a road route (OSRM driving time is close to a two-wheeler's in town).
  factory TravelEstimate.fromRoute(RoadRoute r, {bool fromHome = false}) {
    final km = r.meters / 1000;
    final min = r.seconds != null ? (r.seconds! / 60).ceil() : (km / bikeKmh * 60).round();
    return TravelEstimate(km: km, minutes: math.max(1, min), approx: false, route: r, fromHome: fromHome);
  }

  /// No route: straight line x [roadFactor] at [bikeKmh].
  factory TravelEstimate.straight(double straightKm, {bool fromHome = false}) {
    final km = straightKm * roadFactor;
    return TravelEstimate(km: km, minutes: math.max(1, (km / bikeKmh * 60).round()), approx: true, fromHome: fromHome);
  }

  String kmText() => '${approx ? '~' : ''}${km.toStringAsFixed(1)}';

  /// "6.2 km · about 18 min by bike" / "~6.2 km · …".
  String line(L l) => l.fxRouteBike(kmText(), minutes);
}

double _straightKm(double aLat, double aLng, double bLat, double bLng) {
  const r = 6371.0;
  double rad(double v) => v * math.pi / 180;
  final dLat = rad(bLat - aLat), dLng = rad(bLng - aLng);
  final h = math.pow(math.sin(dLat / 2), 2) + math.cos(rad(aLat)) * math.cos(rad(bLat)) * math.pow(math.sin(dLng / 2), 2);
  return 2 * r * math.asin(math.sqrt(h.toDouble()));
}

/// The estimate right now without waiting for the network: a cached road route, else the straight-line guess, else
/// (no origin at all) the server's `distance_km` from his home. Null when nothing is known.
TravelEstimate? quickTravel(Json job) {
  final lat = (job['lat'] as num?)?.toDouble(), lng = (job['lng'] as num?)?.toDouble();
  final o = travelOrigin(job);
  if (lat != null && lng != null && o != null) {
    final (dLat, dLng) = approxArea(lat, lng);
    final hit = RouteService.instance.cached(o.$1, o.$2, dLat, dLng);
    if (hit != null) return TravelEstimate.fromRoute(hit, fromHome: o.$3);
    return TravelEstimate.straight(_straightKm(o.$1, o.$2, dLat, dLng), fromHome: o.$3);
  }
  final d = job['distance_km'];
  return d is num ? TravelEstimate.straight(d.toDouble(), fromHome: true) : null;
}

/// The road route when the router answers (null offline / in tests: keep [quickTravel]).
Future<TravelEstimate?> fetchTravel(Json job) async {
  final lat = (job['lat'] as num?)?.toDouble(), lng = (job['lng'] as num?)?.toDouble();
  final o = travelOrigin(job);
  if (lat == null || lng == null || o == null) return null;
  final (dLat, dLng) = approxArea(lat, lng);
  final r = await RouteService.instance.fetch(o.$1, o.$2, dLat, dLng);
  return r == null ? null : TravelEstimate.fromRoute(r, fromHome: o.$3);
}

/// Google Maps directions to the approximate area, on a two-wheeler.
Uri directionsUri(double lat, double lng) {
  final (a, b) = approxArea(lat, lng);
  return Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$a,$b&travelmode=two-wheeler');
}

/// Test hook: replaces url_launcher.
@visibleForTesting
Future<bool> Function(Uri uri)? launchOverride;

/// Opens directions to the job's area in Google Maps / the default maps app; a short message when nothing opens.
Future<void> openAreaDirections(BuildContext context, double lat, double lng) async {
  final uri = directionsUri(lat, lng);
  var ok = false;
  try {
    ok = launchOverride != null ? await launchOverride!(uri) : await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && launchOverride == null) {
      final (a, b) = approxArea(lat, lng);
      ok = await launchUrl(Uri.parse('geo:$a,$b?q=$a,$b'), mode: LaunchMode.externalApplication); // any maps app
    }
  } catch (_) {
    ok = false;
  }
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(key: const ValueKey('mapsFailed'), content: Text(L.of(context).fxMapsFailed)));
  }
}

/// "🛵 6.2 km · about 18 min by bike" (+ "from your home" when GPS is off), one bold line that wraps.
class TravelLine extends StatelessWidget {
  const TravelLine({super.key, required this.estimate, this.compact = false});
  final TravelEstimate estimate;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(Icons.two_wheeler_rounded, size: compact ? 18 : 22, color: BC.info),
      const SizedBox(width: 6),
      Expanded(
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: estimate.line(l), style: TextStyle(fontSize: compact ? 14 : 16, fontWeight: FontWeight.w800, color: BC.ink)),
            if (estimate.fromHome) TextSpan(text: ' · ${l.fxRouteFromHome}', style: TextStyle(fontSize: compact ? 13 : 14, fontWeight: FontWeight.w500, color: BC.inkSoft)),
          ]),
          key: const ValueKey('travelLine'),
          style: const TextStyle(height: 1.35),
        ),
      ),
    ]);
  }
}
