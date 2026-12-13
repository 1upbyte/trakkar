import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:trakkar/app_state.dart';
import 'package:trakkar/models/named_place.dart';
import 'package:trakkar/models/theme_preference.dart';
import 'package:trakkar/models/traccar_device.dart';
import 'package:trakkar/models/traccar_position.dart';
import 'package:trakkar/screens/home_screen.dart';
import 'package:trakkar/screens/people_screen.dart';
import 'package:trakkar/widgets/battery_icon.dart';
import 'package:trakkar/widgets/location_freshness_dot.dart';

import '../support/person_sheet_scenarios.dart';
import '../support/person_sheet_state.dart';

void main() {
  testWidgets('lists every person and prefers a friendly place', (
    tester,
  ) async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final state = AppState();
    addTearDown(state.dispose);
    expect(state.themePreference, ThemePreference.system);

    state.devices = const [
      TraccarDevice(
        id: 1,
        name: 'Alex',
        uniqueId: 'alex',
        status: 'online',
        raw: {},
      ),
      TraccarDevice(
        id: 2,
        name: 'Blake',
        uniqueId: 'blake',
        status: 'offline',
        raw: {},
      ),
    ];
    state.positions = const {
      1: TraccarPosition(
        id: 10,
        deviceId: 1,
        latitude: 40.7128,
        longitude: -74.0060,
        valid: true,
      ),
    };
    state.namedPlaces = const [
      NamedPlace(
        id: 'home',
        name: 'Home',
        latitude: 40.7128,
        longitude: -74.0060,
        radiusMeters: 150,
      ),
    ];

    int? selected;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: MaterialApp(
          home: Scaffold(
            body: PeopleScreen(onShowOnMap: (id) => selected = id),
          ),
        ),
      ),
    );

    expect(find.text('Alex'), findsOneWidget);
    expect(find.textContaining('Home · Update time unknown'), findsOneWidget);
    expect(find.text('Blake'), findsOneWidget);
    expect(find.text('No location reported'), findsOneWidget);
    await tester.tap(find.text('Blake'));
    expect(selected, isNull);
    await tester.tap(find.text('Alex'));
    expect(selected, 1);
  });

  testWidgets(
    'selecting a person opens their map and works again after switching tabs',
    (tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      final state = PersonSheetState();
      addTearDown(state.dispose);
      state.devices = [
        ...state.devices,
        const TraccarDevice(
          id: 2,
          name: 'Blake',
          uniqueId: 'blake',
          status: 'offline',
          raw: {},
        ),
      ];
      state.positions = {
        ...state.positions,
        2: const TraccarPosition(
          id: 2,
          deviceId: 2,
          latitude: 40.7128,
          longitude: -74.006,
          valid: true,
          address: 'City Hall',
        ),
      };
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      for (final id in [2, 2, 1]) {
        final name = state.devices.singleWhere((item) => item.id == id).name;
        final position = state.positions[id]!;
        await tester.tap(find.text('People').last);
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
        final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
        final camera = map.mapController!.camera;
        expect(camera.center.latitude, closeTo(position.latitude, 0.00001));
        expect(camera.center.longitude, closeTo(position.longitude, 0.00001));
        expect(camera.zoom, greaterThanOrEqualTo(18));
        expect(personSheetList(), findsOneWidget);
        expect(find.text(name), findsOneWidget);
      }
      await tester.tap(find.text('People').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Map').last);
      await tester.pumpAndSettle();
      expect(personSheetList(), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('avatar freshness follows GPS time regardless of online status', (
    tester,
  ) async {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    final state = AppState();
    addTearDown(state.dispose);
    state.devices = const [
      TraccarDevice(
        id: 1,
        name: 'Alex',
        uniqueId: 'alex',
        status: 'online',
        raw: {},
      ),
      TraccarDevice(
        id: 2,
        name: 'Blake',
        uniqueId: 'blake',
        status: 'offline',
        raw: {},
      ),
    ];
    final now = DateTime.now();
    state.positions = {
      for (final id in [1, 2])
        id: TraccarPosition(
          id: id,
          deviceId: id,
          latitude: 40,
          longitude: -74,
          valid: true,
          fixTime: id == 1 ? now.subtract(const Duration(minutes: 1)) : now,
          address: 'Home',
          attributes: {'batteryLevel': id == 1 ? 20 : 21},
        ),
    };
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: Scaffold(body: PeopleScreen())),
      ),
    );

    Color? dotFor(String name) {
      final tile = find.ancestor(
        of: find.text(name),
        matching: find.byType(ListTile),
      );
      final dot = find.descendant(
        of: tile,
        matching: find.byType(LocationFreshnessDot),
      );
      final container = tester.widget<Container>(
        find.descendant(of: dot, matching: find.byType(Container)),
      );
      return (container.decoration! as BoxDecoration).color;
    }

    final badge = find.byType(LowBatteryBadge);
    expect(badge, findsOneWidget);
    expect(
      tester.getBottomLeft(badge).dy - tester.getTopLeft(badge).dy,
      closeTo(17, 0.01),
    );
    expect(tester.widget<LowBatteryBadge>(badge).battery.percent, 20);
    expect(dotFor('Alex'), Colors.grey);
    expect(dotFor('Blake'), const Color(0xFF36A269));
    await tester.pump(const Duration(seconds: 15));
    expect(dotFor('Blake'), Colors.grey);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
