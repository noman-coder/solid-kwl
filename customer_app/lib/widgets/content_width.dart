import 'package:flutter/material.dart';

/// Bare phone / tablet par content ko beech mein ek munasib chaurai tak rakhta hai
/// (chhote phone par poori chaurai). Har form / list screen isi mein lapete.
class ContentWidth extends StatelessWidget {
  final Widget child;
  final double maxWidth;

  /// true ho to sirf child jitni height leta hai (bottomNavigationBar / neeche ki patti ke liye zaroori,
  /// warna patti poori screen ghair leti hai).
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
