import 'traccar_device.dart';
import 'traccar_position.dart';

typedef BatterySaverReport = ({bool enabled, int observedAt});

class BatteryStatus {
  const BatteryStatus({
    this.percent,
    this.saver = false,
    this.charging = false,
  });

  factory BatteryStatus.from(
    TraccarPosition? position,
    TraccarDevice? device, {
    BatterySaverReport? report,
  }) {
    final attributes = position?.attributes;
    final fixSaver = _flag(attributes?['batterySaver']);
    final fixTime = position?.fixTime?.millisecondsSinceEpoch;
    // Only a fix that actually sampled saver mode can supersede a report.
    final useReport =
        report != null &&
        (fixSaver == null || fixTime == null || report.observedAt >= fixTime);
    final level = switch (attributes?['batteryLevel']) {
      num value => value,
      String value => num.tryParse(value),
      _ => null,
    };
    return BatteryStatus(
      percent: level != null && level >= 0 && level <= 100
          ? level.round()
          : null,
      charging:
          _flag(attributes?['charge'] ?? attributes?['charging']) ?? false,
      saver: useReport ? report.enabled : fixSaver ?? deviceSaver(device),
    );
  }

  static const saverAttribute = 'trakkarBatterySaver';

  static bool deviceSaver(TraccarDevice? device) =>
      _flag(device?.attributes[saverAttribute]) ?? false;

  final int? percent;
  final bool saver;
  final bool charging;

  bool get low => percent != null && percent! <= 20;

  static bool? _flag(Object? value) => switch (value) {
    true || 1 || '1' || 'true' => true,
    false || 0 || '0' || 'false' => false,
    _ => null,
  };
}
