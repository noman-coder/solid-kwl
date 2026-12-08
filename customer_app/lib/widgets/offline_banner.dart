import 'package:flutter/material.dart';

import '../services/api.dart';

/// Bar at the top of the screen when there is no connection to the internet / server (old data stays visible).
/// `Api.offline` turns itself off on any successful request; tapping 'Retry' runs [onRetry].
class OfflineBanner extends StatelessWidget {
  final VoidCallback? onRetry;
  const OfflineBanner({super.key, this.onRetry});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: Api.offline,
      builder: (context, off, _) {
        if (!off) return const SizedBox.shrink();
        return Material(
          color: const Color(0xFFFEF3C7),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(
              children: [
                const Icon(Icons.wifi_off_rounded, size: 18, color: Color(0xFF92400E)),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('No internet connection - showing cached data',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF92400E))),
                ),
                if (onRetry != null)
                  TextButton(
                    onPressed: onRetry,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      foregroundColor: const Color(0xFF92400E),
                    ),
                    child: const Text('Retry', style: TextStyle(fontWeight: FontWeight.w800)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
