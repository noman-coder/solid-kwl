import 'package:flutter/material.dart';

/// Keeps content centered at a suitable width on large phones / tablets
/// (full width on small phones). Wrap every form / list screen in this.
class ContentWidth extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  /// If true, takes only the child's height (needed for bottomNavigationBar / bottom bars,
  /// otherwise the bar takes over the whole screen).
  final bool shrinkHeight;
  const ContentWidth({super.key, required this.child, this.maxWidth = 560, this.shrinkHeight = false});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: shrinkHeight ? 1 : null,
      child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child),
    );
  }
}
