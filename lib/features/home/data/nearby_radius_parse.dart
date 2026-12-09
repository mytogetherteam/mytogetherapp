/// Reads the admin "around the shop" distance from an API body.
/// Returns null when the value is missing or outside 1–100 km.
double? parseNearbyRadiusKm(Object? body) {
  if (body is! Map) return null;
  final rawData = body['data'];
  final source = rawData is Map ? rawData : body;
  final raw = source['radiusKm'];
  final km = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
  if (km == null || km < 1 || km > 100) return null;
  return km;
}
