import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../core/location.dart';
import '../core/routing.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart' show BtnLabel;
import 'media.dart' show AppImage;

const _tiles = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

Widget _attribution() => const Positioned(
      right: 6,
      bottom: 4,
      child: DecoratedBox(
        decoration: BoxDecoration(color: Color(0xB3FFFFFF), borderRadius: BorderRadius.all(Radius.circular(6))),
        child: Padding(padding: EdgeInsets.symmetric(horizontal: 6, vertical: 1), child: Text('© OpenStreetMap · OSRM', style: TextStyle(fontSize: 10, height: 1.3, color: BC.inkSoft))),
      ),
    );

/// Where the job is. Before a worker is hired we show only the AREA (a soft circle, no exact
/// pin) — the customer's exact address is revealed only to the hired worker.
/// fx7: with [me] known the map opens fitted to both him and the job; [route] (road points to the approximate area)
/// is drawn as a blue line.
class JobMap extends StatelessWidget {
  const JobMap({super.key, required this.lat, required this.lng, this.exact = false, this.me, this.height = 180, this.onDirections, this.route});
  final double lat, lng;
  final bool exact;
  final (double, double)? me;
  final double height;
  final VoidCallback? onDirections;
  final List<(double, double)>? route;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final job = LatLng(lat, lng);
    final line = route == null || route!.length < 2 ? null : [for (final p in route!) LatLng(p.$1, p.$2)];
    final fitPts = <LatLng>[job, if (me != null) LatLng(me!.$1, me!.$2), ...?line];
    final fit = fitPts.length < 2 ? null : CameraFit.bounds(bounds: LatLngBounds.fromPoints(fitPts), padding: const EdgeInsets.fromLTRB(36, 36, 36, 56), maxZoom: exact ? 16 : 15);
    return ClipRRect(
      borderRadius: BorderRadius.circular(BC.r),
      child: SizedBox(
        height: height,
        child: Stack(children: [
          FlutterMap(
            // re-fit when the road route arrives (a new key = a fresh camera on the new bounds)
            key: ValueKey('jobMap-${line?.length ?? 0}'),
            options: MapOptions(
              initialCenter: job,
              initialZoom: exact ? 16 : 14,
              initialCameraFit: fit,
              interactionOptions: const InteractionOptions(flags: InteractiveFlag.pinchZoom | InteractiveFlag.drag),
            ),
            children: [
              if (AppImage.allowNetwork) TileLayer(urlTemplate: _tiles, userAgentPackageName: 'com.buildcrew.app'),
              if (line != null)
                PolylineLayer(polylines: [Polyline(points: line, color: BC.info.withValues(alpha: 0.85), strokeWidth: 5, borderStrokeWidth: 2, borderColor: Colors.white)]),
              if (!exact)
                CircleLayer(circles: [
                  CircleMarker(point: job, radius: 400, useRadiusInMeter: true, color: BC.brand.withValues(alpha: 0.18), borderColor: BC.brand, borderStrokeWidth: 2),
                ]),
              MarkerLayer(markers: [
                if (me != null)
                  Marker(
                    point: LatLng(me!.$1, me!.$2),
                    width: 22,
                    height: 22,
                    child: Container(decoration: BoxDecoration(color: BC.info, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3))),
                  ),
                if (exact)
                  Marker(point: job, width: 44, height: 44, alignment: Alignment.topCenter, child: const Icon(Icons.location_on_rounded, color: BC.brand, size: 44)),
              ]),
            ],
          ),
          _attribution(),
          if (onDirections != null)
            Positioned(
              left: 10,
              bottom: 10,
              child: FilledButton.icon(
                key: const ValueKey('mapDirections'),
                onPressed: onDirections,
                style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    textStyle: const TextStyle(fontFamily: BC.fontFamily, fontSize: 15, fontWeight: FontWeight.w600, height: 1.3)),
                icon: const Icon(Icons.directions_rounded, size: 20),
                label: BtnLabel(l.directions),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Customer picks the job location: centre pin stays fixed, the map moves under it.
/// "Use my location" jumps to GPS; the address is looked up whenever the map stops moving.
class LocationPicker extends StatefulWidget {
  const LocationPicker({super.key, required this.initial, required this.onChanged, this.height = 260, this.initialZoom = 16});
  final LatLng initial;
  final double initialZoom;
  final void Function(LatLng point) onChanged;
  final double height;
  @override
  State<LocationPicker> createState() => LocationPickerState();
}

class LocationPickerState extends State<LocationPicker> {
  final _map = MapController();
  bool _moving = false;

  /// fx7: the inline map stayed a grey grid after "Location captured ✓": the GPS answer arrived before the map had a
  /// size, `move` threw (swallowed) or moved a camera without a viewport, and no tiles loaded until the user touched the
  /// map. Moves asked for before the map is ready are now kept and done once it is ([onMapReady] + next frame).
  bool _ready = false;
  LatLng? _pending;
  bool _moved = false; // a programmatic move already happened: the first-frame nudge must not undo it

  /// Zoom used when the map jumps to a captured location (street level, the pin readable).
  static const focusZoom = 16.0;

  @visibleForTesting
  bool get ready => _ready;

  @visibleForTesting
  (double, double, double) get camera => (_map.camera.center.latitude, _map.camera.center.longitude, _map.camera.zoom);

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  void moveTo(LatLng p) {
    if (!_ready) {
      _pending = p;
      return;
    }
    try {
      _map.move(p, focusZoom);
      _moved = true;
    } catch (_) {
      _pending = p; // not laid out after all: done on the next ready frame
      WidgetsBinding.instance.addPostFrameCallback((_) => _flush());
    }
  }

  void _onReady() {
    _ready = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _flush());
  }

  void _flush() {
    if (!mounted) return;
    final p = _pending;
    _pending = null;
    try {
      if (p != null) {
        _map.move(p, focusZoom);
        _moved = true;
      } else if (!_moved) {
        // the first real camera event: makes the tile layer load for the laid-out size right away
        _map.move(widget.initial, widget.initialZoom);
      }
    } catch (_) {}
  }

  @override
  void didUpdateWidget(LocationPicker old) {
    super.didUpdateWidget(old);
    // a new location captured from outside (GPS button, draft restored): re-centre unless he is dragging
    final i = widget.initial;
    if (_moving || (old.initial.latitude == i.latitude && old.initial.longitude == i.longitude)) return;
    if (!_ready) {
      _pending = i;
      return;
    }
    try {
      final c = _map.camera.center;
      if ((c.latitude - i.latitude).abs() > 0.0002 || (c.longitude - i.longitude).abs() > 0.0002) moveTo(i);
    } catch (_) {
      _pending = i;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(BC.rMd),
      child: SizedBox(
        height: widget.height,
        child: Stack(alignment: Alignment.center, children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: widget.initial,
              initialZoom: widget.initialZoom,
              onMapReady: _onReady,
              onPositionChanged: (camera, gesture) {
                if (gesture && !_moving && mounted) setState(() => _moving = true);
              },
              onMapEvent: (e) {
                if (!mounted) return;
                if (e is MapEventMoveEnd || e is MapEventFlingAnimationEnd || e is MapEventDoubleTapZoomEnd) {
                  setState(() => _moving = false);
                  widget.onChanged(_map.camera.center);
                }
              },
            ),
            children: [if (AppImage.allowNetwork) TileLayer(urlTemplate: _tiles, userAgentPackageName: 'com.buildcrew.app')],
          ),
          // fixed centre pin (lifts while dragging)
          IgnorePointer(
            child: AnimatedSlide(
              duration: const Duration(milliseconds: 150),
              offset: Offset(0, _moving ? -0.75 : -0.5),
              child: const Icon(Icons.location_on_rounded, color: BC.brand, size: 52),
            ),
          ),
          _attribution(),
        ]),
      ),
    );
  }
}

/// Distance label from the worker's current position (if known) to a point.
String? distanceFromMe(double lat, double lng) {
  final p = LocationService.last;
  if (p == null) return null;
  return LocationService.km(p.latitude, p.longitude, lat, lng).toStringAsFixed(1);
}


/// Live trip map (customer + worker): the house, the worker snapped onto the ROAD route (not a straight
/// line through the air), the route drawn grey/blue with the travelled part in brand colour, fitted to the
/// route, and "2.4 km by road · 9 min" from it. Falls back to a straight line when no route is available.
class TrackingMap extends StatefulWidget {
  const TrackingMap({super.key, required this.houseLat, required this.houseLng, this.workerLat, this.workerLng, this.height = 220, this.route});
  final double houseLat, houseLng;
  final double? workerLat, workerLng;
  final double height;

  /// Optional route from the trip data (`tracking.route`: [[lat, lng], …]); otherwise fetched from the routing service.
  final List<dynamic>? route;

  @override
  State<TrackingMap> createState() => _TrackingMapState();
}

class _TrackingMapState extends State<TrackingMap> {
  final _map = MapController();
  RoadRoute? _route;
  int _routeLen = -1;
  bool _fetching = false, _fitted = false;

  @override
  void initState() {
    super.initState();
    _ensureRoute();
  }

  @override
  void didUpdateWidget(TrackingMap old) {
    super.didUpdateWidget(old);
    _ensureRoute();
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  void _ensureRoute() {
    final given = widget.route;
    if (given != null && given.length >= 2) {
      if (given.length == _routeLen && _route != null) return;
      try {
        _route = RoadRoute([for (final p in given) ((p[0] as num).toDouble(), (p[1] as num).toDouble())]);
        _routeLen = given.length;
        _fitted = false;
        _fitSoon();
        return;
      } catch (_) {/* malformed: fall through to fetching */}
    }
    if (_route != null || _fetching || widget.workerLat == null) return;
    final fLat = widget.workerLat!, fLng = widget.workerLng!;
    final svc = RouteService.instance;
    final hit = svc.cached(fLat, fLng, widget.houseLat, widget.houseLng);
    if (hit != null) {
      _route = hit;
      return;
    }
    _fetching = true;
    svc.fetch(fLat, fLng, widget.houseLat, widget.houseLng).then((r) {
      _fetching = false;
      if (!mounted || r == null) return;
      setState(() {
        _route = r;
        _fitted = false;
      });
      _fitSoon();
    });
  }

  void _fitSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final r = _route;
      if (!mounted || r == null || _fitted) return;
      try {
        _map.fitCamera(CameraFit.bounds(bounds: _boundsOf(r), padding: const EdgeInsets.all(40), maxZoom: 17));
        _fitted = true;
      } catch (_) {/* map not laid out yet: the initial fit already covers it */}
    });
  }

  LatLngBounds _boundsOf(RoadRoute r) => LatLngBounds.fromPoints([for (final p in r.points) LatLng(p.$1, p.$2)]);

  List<LatLng> _ll(List<LatLngPair> l) => [for (final p in l) LatLng(p.$1, p.$2)];

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final house = LatLng(widget.houseLat, widget.houseLng);
    final rawWorker = widget.workerLat == null ? null : LatLng(widget.workerLat!, widget.workerLng!);
    final route = _route;
    LatLng? worker = rawWorker;
    List<LatLng>? done, left, full;
    String? stats;
    if (route != null) {
      full = _ll(route.points);
      if (rawWorker != null) {
        final s = route.snap(rawWorker.latitude, rawWorker.longitude);
        if (s.offMeters < 200) worker = LatLng(s.point.$1, s.point.$2); // ride ON the road
        done = _ll(route.upTo(s.along));
        left = _ll(route.from(s.along));
        final remainM = math.max(0.0, route.length - s.along);
        final frac = route.length <= 0 ? 0.0 : remainM / route.length;
        final min = route.seconds != null ? math.max(1, (route.seconds! * frac / 60).ceil()) : math.max(1, (remainM / 1000 / 20 * 60).round());
        stats = l.routeByRoad((remainM / 1000).toStringAsFixed(1), min);
      } else {
        stats = l.routeByRoad((route.meters / 1000).toStringAsFixed(1), route.seconds == null ? math.max(1, (route.meters / 1000 / 20 * 60).round()) : math.max(1, (route.seconds! / 60).ceil()));
      }
    }
    final bounds = route != null ? _boundsOf(route) : (worker == null ? null : LatLngBounds.fromPoints([house, worker]));
    return ClipRRect(
      borderRadius: BorderRadius.circular(BC.r),
      child: SizedBox(
        height: widget.height,
        child: Stack(children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: house,
              initialZoom: 14,
              onMapReady: _fitSoon, // fx7: a route that arrived before the map was ready is fitted now
              initialCameraFit: bounds == null ? null : CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(48), maxZoom: 16),
            ),
            children: [
              if (AppImage.allowNetwork) TileLayer(urlTemplate: _tiles, userAgentPackageName: 'com.buildcrew.app'),
              if (full != null) ...[
                PolylineLayer(polylines: [
                  Polyline(points: left ?? full, color: BC.info.withValues(alpha: 0.75), strokeWidth: 5, borderStrokeWidth: 2, borderColor: Colors.white),
                  if (done != null && done.length >= 2)
                    Polyline(points: done, color: BC.brand, strokeWidth: 5, borderStrokeWidth: 2, borderColor: Colors.white),
                ]),
              ] else if (worker != null)
                PolylineLayer(polylines: [Polyline(points: [worker, house], color: BC.info, strokeWidth: 4)]),
              MarkerLayer(markers: [
                Marker(
                  point: house,
                  width: 44,
                  height: 44,
                  child: Container(
                    decoration: BoxDecoration(color: BC.brand, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3)),
                    child: const Icon(Icons.home_rounded, color: Colors.white, size: 22),
                  ),
                ),
                if (worker != null)
                  Marker(
                    point: worker,
                    width: 44,
                    height: 44,
                    child: Container(
                      decoration: BoxDecoration(color: BC.info, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 3)),
                      child: const Icon(Icons.two_wheeler_rounded, color: Colors.white, size: 22),
                    ),
                  ),
              ]),
            ],
          ),
          if (stats != null)
            Positioned(
              left: 8,
              top: 8,
              right: 8,
              child: Align(
                alignment: Alignment.centerLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(99), boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 4)]),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.route_rounded, size: 16, color: BC.info),
                      const SizedBox(width: 6),
                      Flexible(child: Text(stats, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.3, color: BC.ink))),
                    ]),
                  ),
                ),
              ),
            ),
          _attribution(),
        ]),
      ),
    );
  }
}
