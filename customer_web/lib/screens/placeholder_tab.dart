import 'package:flutter/material.dart';

import '../widgets/empty_state.dart';

/// For a tab that is not built yet: "Coming soon" (it will be replaced by the real screen in later phases).
class PlaceholderTab extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;
  const PlaceholderTab({
    super.key,
    required this.icon,
    required this.title,
    this.message = 'This section is coming soon.',
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    return EmptyState(icon: icon, title: title, message: message, action: action);
  }
}
