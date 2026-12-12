import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:trakkar/app_state.dart';
import 'package:trakkar/main.dart';
import 'package:trakkar/models/traccar_position.dart';

import '../test/support/person_sheet_state.dart';

class _Driver extends PersonSheetState {
  @override
  bool isDriving(TraccarPosition position) => true;

  void drive(double longitude) {
    positions = {
      1: TraccarPosition(
        id: 2,
        deviceId: 1,
        latitude: 40.7527,
        longitude: longitude,
        speed: 35,
        valid: true,
      ),
    };
    notifyListeners();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('camera follows the interpolated driver until a pan', (
    tester,
  ) async {
    final state = _Driver();
    addTearDown(state.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const TrakkarApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final marker = find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.identifier == 'person-marker-1',
    );
    final map = MapController.of(tester.element(marker));
    await tester.tap(marker);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    state.drive(-73.974);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(map.camera.center.longitude, inExclusiveRange(-73.9772, -73.974));
    expect(
      tester.getCenter(marker).dx,
      closeTo(tester.getCenter(find.byType(FlutterMap)).dx, 2),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(map.camera.center.longitude, closeTo(-73.974, 1e-6));
    await tester.dragFrom(const Offset(80, 220), const Offset(120, 0));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    final center = map.camera.center;
    state.drive(-73.971);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(map.camera.center, center);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
