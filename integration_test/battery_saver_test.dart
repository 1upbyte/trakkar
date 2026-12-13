import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:trakkar/app_state.dart';
import 'package:trakkar/services/tracker_service.dart';
import 'package:trakkar/services/tracking/live_tracking_service.dart';
import 'package:trakkar/widgets/battery_icon.dart';

import '../test/support/person_sheet_scenarios.dart';
import '../test/support/person_sheet_state.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('saver updates on an open card without another GPS fix', (
    tester,
  ) async {
    await launchPersonMap(tester);
    // Exercise the platform bridge too. The two viewer readings below are
    // controlled independently of the simulator's actual power state.
    final nativeSaver = await TrackerService().batterySaverChanges.first
        .timeout(const Duration(seconds: 5));
    expect(nativeSaver, isA<bool>());
    final state =
        tester.element(find.text('A').first).read<AppState>()
            as PersonSheetState;
    state.reportBattery({'batteryLevel': 15});
    final fix = state.positions[1];
    final requests = <http.Request>[];
    const channel = MethodChannel('test/battery-saver');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => null,
    );
    addTearDown(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final viewer = LiveTrackingService(
      sessionCookie: 'JSESSIONID=test',
      uniqueId: 'viewer',
      endpoint: 'https://live.test',
      channel: channel,
      onBatterySavers: state.applyBatterySavers,
      client: MockClient((request) async {
        if (request.method == 'DELETE') return http.Response('{}', 200);
        requests.add(request);
        return http.Response(
          jsonEncode({
            'batterySavers': {
              '1': {
                'enabled': requests.length == 1,
                'observedAt': requests.length * 1000,
              },
            },
          }),
          200,
        );
      }),
    );
    addTearDown(viewer.dispose);
    viewer.setDevices([1]);
    viewer.setVisible(true);
    await tester.pump(const Duration(milliseconds: 500));
    expect(requests.single.url.path, startsWith('/v1/views/'));
    expect(state.batteryFor(fix, state.devices.first).saver, isTrue);
    expect(find.byType(LowBatteryBadge), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await binding.takeScreenshot('battery-saver-marker');
    await tester.tap(find.text('A').first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
    expectPersonSummaryVisible(tester);
    expect(find.text('15%'), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsNWidgets(2));
    expect(
      find.textContaining('Alex has battery saver enabled'),
      findsOneWidget,
    );
    await binding.takeScreenshot('battery-saver-on');

    for (var i = 0; i < 16 && requests.length < 2; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(requests.map((r) => r.method), ['PUT', 'PUT']);
    expect(state.positions[1], same(fix));
    expect(find.text('15%'), findsOneWidget);
    expect(find.byType(LowBatteryBadge), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsNothing);
    expect(find.textContaining('battery saver enabled'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expectPersonSummaryVisible(tester);
    await binding.takeScreenshot('battery-saver-off');
    viewer.setVisible(false);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
