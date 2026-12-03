import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

const Color kStarColor = Color(0xFFF59E0B);

/// Sirf dikhane wale sitare (1..5). `size` chhota rakh sakte hain list ke liye.
class StarsView extends StatelessWidget {
  final int stars;
  final double size;
  const StarsView({super.key, required this.stars, this.size = 16});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(i <= stars ? Icons.star_rounded : Icons.star_outline_rounded,
              size: size, color: i <= stars ? kStarColor : kBorder),
      ],
    );
  }
}

/// Dabane wale bare sitare (rating chunne ke liye). 0 = abhi kuch nahi chuna.
class StarPicker extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final bool enabled;
  const StarPicker({super.key, required this.value, required this.onChanged, this.enabled = true});

  static String labelFor(int v) {
    switch (v) {
      case 1:
        return 'Bohat bura';
      case 2:
        return 'Theek nahi';
      case 3:
        return 'Theek thaak';
      case 4:
        return 'Acha';
      case 5:
        return 'Bohat acha';
      default:
        return 'Sitare dabayein';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 1; i <= 5; i++)
              Semantics(
                button: true,
                label: '$i sitare',
                child: InkResponse(
                  radius: 26,
                  onTap: enabled
                      ? () {
                          HapticFeedback.selectionClick();
                          onChanged(i);
                        }
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Icon(i <= value ? Icons.star_rounded : Icons.star_outline_rounded,
                        size: 42, color: i <= value ? kStarColor : kBorder),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(labelFor(value),
            style: TextStyle(fontWeight: FontWeight.w800, color: value == 0 ? kMuted : kInk, fontSize: 13.5)),
      ],
    );
  }
}
