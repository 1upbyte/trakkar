import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trakkar/models/battery_status.dart';
import 'package:trakkar/models/traccar_device.dart';
import 'package:trakkar/models/traccar_position.dart';
import 'package:trakkar/widgets/battery_icon.dart';

void main() {
  BatteryStatus status(
    Map<String, dynamic> attributes, {
    TraccarDevice? device,
  }) => BatteryStatus.from(
    TraccarPosition.fromJson({
      'id': 1,
      'deviceId': 1,
      'latitude': 0,
      'longitude': 0,
      'attributes': attributes,
    }),
    device,
  );

  test('colors and low badge use the same rounded percentage', () {
    for (final (value, low, color) in [
      (0, true, const Color(0xFFFF5252)),
      (10.0, true, const Color(0xFFFF5252)),
      ('11', true, const Color(0xFFFFD43B)),
      (20, true, const Color(0xFFFFD43B)),
      (20.9, false, const Color(0xFF42CE83)),
      (21, false, const Color(0xFF42CE83)),
      (100, false, const Color(0xFF42CE83)),
    ]) {
      final battery = status({'batteryLevel': value});
      expect(battery.low, low);
      expect(BatteryIcon(battery).color, color);
    }
    for (final value in [null, -1, 101, 'unknown', 'NaN']) {
      final battery = status({'batteryLevel': value});
      expect(battery.percent, isNull);
      expect(battery.low, isFalse);
    }
  });

  testWidgets('fill rounds to tenths while the label stays exact', (
    tester,
  ) async {
    for (final (level, fraction) in [
      (null, 0.0),
      (0, 0.0),
      (4, 0.0),
      (5, 0.1),
      (14, 0.1),
      (15, 0.2),
      (53, 0.5),
      (94, 0.9),
      (95, 1.0),
      (100, 1.0),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: BatteryDetails(
              name: 'Alex',
              battery: BatteryStatus(
                percent: level,
                saver: true,
                charging: true,
              ),
            ),
          ),
        ),
      );

      final track = find.descendant(
        of: find.byType(BatteryIcon),
        matching: find.byType(FractionallySizedBox),
      );
      final fill = find.descendant(
        of: track,
        matching: find.byType(ColoredBox),
      );
      expect(
        tester.getSize(fill).width,
        closeTo(tester.getSize(track).width * fraction, 0.01),
      );
      expect(tester.getTopLeft(fill).dx, tester.getTopLeft(track).dx);
      expect(
        find.text(level == null ? 'Battery unknown' : '$level%'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.add_rounded), findsOneWidget);
      expect(find.byIcon(Icons.bolt), findsOneWidget);
    }
  });

  test('only a newer explicit saver reading overrides a sidecar report', () {
    BatteryStatus reading(Map<String, dynamic> attributes, int timestamp) =>
        BatteryStatus.from(
          TraccarPosition(
            id: 1,
            deviceId: 1,
            latitude: 0,
            longitude: 0,
            valid: true,
            fixTime: DateTime.fromMillisecondsSinceEpoch(timestamp),
            attributes: attributes,
          ),
          null,
          report: (enabled: true, observedAt: 2000),
        );
    expect(reading({'batterySaver': false}, 1000).saver, isTrue);
    expect(reading({'batterySaver': false}, 3000).saver, isFalse);
    expect(reading({'batteryLevel': 78}, 4000).saver, isTrue);
  });

  test('position saver status overrides the last device setting', () {
    final device = TraccarDevice.fromJson({
      'id': 1,
      'attributes': {'trakkarBatterySaver': true},
    });
    final battery = status({'charge': 'true'}, device: device);
    expect(battery.saver, isTrue);
    expect(battery.charging, isTrue);
    expect(status({'batterySaver': false}, device: device).saver, isFalse);
  });
}
