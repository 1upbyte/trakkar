import 'package:flutter/material.dart';

import '../models/battery_status.dart';

class BatteryIcon extends StatelessWidget {
  const BatteryIcon(this.battery, {super.key});

  final BatteryStatus battery;

  Color get color => switch (battery.percent) {
    null => const Color(0xFFB0B6BF),
    <= 10 => const Color(0xFFFF5252),
    <= 20 => const Color(0xFFFFD43B),
    _ => const Color(0xFF42CE83),
  };

  @override
  Widget build(BuildContext context) {
    final level = battery.percent;
    final fill = ((level ?? 0) / 10).round() / 10;
    final ink = level != null && fill == 0
        ? color
        : Theme.of(context).colorScheme.onSurface;
    return Semantics(
      label: [
        level == null ? 'Battery unknown' : 'Battery $level%',
        if (battery.saver) 'Battery saver enabled',
        if (battery.charging) 'Charging',
      ].join(', '),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: battery.saver && battery.charging ? 34 : 27,
            height: 19,
            decoration: BoxDecoration(
              color: Color.lerp(Colors.white, color, 0.2),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: ink, width: 1.5),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2.5),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: fill,
                    child: ColoredBox(color: color),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (battery.saver)
                        const Icon(
                          Icons.add_rounded,
                          size: 15,
                          weight: 700,
                          color: Colors.black,
                        ),
                      if (battery.charging)
                        const Icon(Icons.bolt, size: 15, color: Colors.black),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Container(width: 2.5, height: 8, color: ink),
        ],
      ),
    );
  }
}

class LowBatteryBadge extends StatelessWidget {
  const LowBatteryBadge(this.battery, {super.key});

  final BatteryStatus battery;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(7),
      boxShadow: const [BoxShadow(blurRadius: 4, color: Color(0x33000000))],
    ),
    child: Padding(
      padding: const EdgeInsets.all(3),
      child: BatteryIcon(battery),
    ),
  );
}

class BatteryDetails extends StatelessWidget {
  const BatteryDetails({required this.name, required this.battery, super.key});

  final String name;
  final BatteryStatus battery;

  @override
  Widget build(BuildContext context) {
    final level = battery.percent;
    return Column(
      children: [
        Wrap(
          spacing: 8,
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            BatteryIcon(battery),
            ExcludeSemantics(
              child: Text(
                level == null ? 'Battery unknown' : '$level%',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ],
        ),
        if (battery.saver)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '$name has battery saver enabled, so tracking accuracy / frequency may be reduced.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
