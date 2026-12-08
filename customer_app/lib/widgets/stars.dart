import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

const Color kStarColor = Color(0xFFF59E0B);

/// Display-only stars (1..5). Use a smaller `size` for lists.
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

/// Large tappable stars (for choosing a rating). 0 = nothing chosen yet.
class StarPicker extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final bool enabled;
  const StarPicker({super.key, required this.value, required this.onChanged, this.enabled = true});

  static String labelFor(int v) {
    switch (v) {
      case 1:
        return 'Very bad';
      case 2:
        return 'Bad';
      case 3:
        return 'Okay';
      case 4:
        return 'Good';
      case 5:
        return 'Very good';
      default:
        return 'Tap a star';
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
                label: i == 1 ? '$i star' : '$i stars',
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
