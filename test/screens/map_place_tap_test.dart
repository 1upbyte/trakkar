import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:trakkar/app_state.dart';
import 'package:trakkar/models/named_place.dart';
import 'package:trakkar/screens/map_screen.dart';
import 'package:trakkar/screens/places_screen.dart';

void main() {
  testWidgets(
    'tapping on a named place or its label on the map does not open Named places',
    (tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      const center = LatLng(40.7128, -74.006);
      const place = NamedPlace(
        id: 'home',
        name: 'Home',
        latitude: 40.7128,
        longitude: -74.006,
        radiusMeters: 500,
      );
      final state = AppState()..namedPlaces = const [place];
      addTearDown(state.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: const MaterialApp(home: MapScreen(visible: true)),
        ),
      );
      await tester.pumpAndSettle();

      final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
      map.mapController!.move(center, 16);
      await tester.pumpAndSettle();

      expect(find.text('Home'), findsOneWidget);

      // Tap directly on the visible place label.
      await tester.tap(find.text('Home'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(PlacesScreen), findsNothing);
      expect(find.text('Named places'), findsNothing);

      // Tap inside the place's radius away from the label center.
      final mapCenter = tester.getCenter(find.byType(FlutterMap));
      await tester.tapAt(mapCenter + const Offset(0, 60));
      await tester.pumpAndSettle();
      expect(find.byType(PlacesScreen), findsNothing);
      expect(find.text('Named places'), findsNothing);
    },
  );
}
