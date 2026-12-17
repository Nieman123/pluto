import 'dart:async';

import 'package:geolocator/geolocator.dart';

/// Why the map could not show where someone is.
enum FestivalLocationProblem { servicesOff, denied, deniedForever, failed }

/// A GPS fix: degrees, and accuracy in metres.
typedef FestivalFix = ({double latitude, double longitude, double accuracy});

/// Asks for permission once, then streams fixes while the map is open.
/// Positions never leave the device.
class FestivalLocator {
  const FestivalLocator();

  Future<FestivalLocationProblem?> prepare() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return FestivalLocationProblem.servicesOff;
      }
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      return switch (permission) {
        LocationPermission.deniedForever =>
          FestivalLocationProblem.deniedForever,
        LocationPermission.denied => FestivalLocationProblem.denied,
        _ => null,
      };
    } catch (_) {
      return FestivalLocationProblem.failed;
    }
  }

  Stream<FestivalFix> watch() =>
      Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 4,
        ),
      ).map(
        (Position p) => (
          latitude: p.latitude,
          longitude: p.longitude,
          accuracy: p.accuracy,
        ),
      );

  Future<void> openSettings() async {
    try {
      await Geolocator.openAppSettings();
    } catch (_) {
      // Not available on this platform (web).
    }
  }
}
