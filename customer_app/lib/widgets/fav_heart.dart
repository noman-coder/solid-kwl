import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../screens/login.dart';
import '../services/app_state.dart';
import '../services/favorites_controller.dart';
import '../theme.dart';

enum FavKind { product, store }

/// Dil ka rang (pasandida).
const Color kHeart = Color(0xFFE11D48);

/// Dil ka button style: card ke kone par chhota (`badge`), Store page ke upar gol (`round`, baqi buttons jaisa),
/// ya AppBar ka saada icon (`plain`).
enum FavStyle { badge, round, plain }

/// Dil dabane par: login na ho to login ka prompt; warna pasandida mein daalo / nikalo (foran badalta hai, server ghalti
/// de to wapas). Nikalne par 'Wapas' (undo) ka option. `onChanged` kamyab badlav (daalna / nikalna / undo) par bulata hai.
Future<void> toggleFavorite(
  BuildContext context, {
  required FavKind kind,
  required int id,
  String name = '',
  ValueChanged<bool>? onChanged,
}) async {
  final state = AppScope.read(context);
  final messenger = ScaffoldMessenger.of(context);
  HapticFeedback.selectionClick();

  Future<FavoriteOutcome> apply(bool saved) =>
      kind == FavKind.product ? state.favorites.setProduct(id, saved) : state.favorites.setStore(id, saved);

  var want = kind == FavKind.product ? !state.favorites.isProduct(id) : !state.favorites.isStore(id);

  if (!state.loggedIn) {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Login zaroori hai'),
        content: Text(kind == FavKind.product
            ? 'Pasandida products save karne ke liye pehle login karein.'
            : 'Pasandida stores save karne ke liye pehle login karein.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Baad mein')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Login karein')),
        ],
      ),
    );
    if (go != true || !context.mounted) return;
    final ok = await ensureLoggedIn(context);
    if (!ok) return;
    want = true; // login ke baad wohi cheez pasandida mein daalni thi
  }

  final out = await apply(want);
  messenger.hideCurrentSnackBar();
  if (!out.ok) {
    messenger.showSnackBar(SnackBar(content: Text(out.message)));
    return;
  }
  onChanged?.call(out.saved);
  if (out.saved) {
    messenger.showSnackBar(SnackBar(
      content: Text(name.isEmpty ? out.message : '$name - ${out.message}', maxLines: 2, overflow: TextOverflow.ellipsis),
      duration: const Duration(seconds: 2),
    ));
  } else {
    messenger.showSnackBar(SnackBar(
      content: Text(name.isEmpty ? out.message : '$name - ${out.message}', maxLines: 2, overflow: TextOverflow.ellipsis),
      action: SnackBarAction(
        label: 'Wapas',
        textColor: kOrangeSoft,
        onPressed: () async {
          final back = await apply(true);
          if (back.ok) onChanged?.call(true);
        },
      ),
    ));
  }
}

/// Product ya store ka dil. Halat `AppState.favorites` se aati hai (sab jagah ek jaisi).
class FavHeart extends StatelessWidget {
  final FavKind kind;
  final int id;
  final String name;
  final FavStyle style;
  final ValueChanged<bool>? onChanged;

  const FavHeart({
    super.key,
    required this.kind,
    required this.id,
    this.name = '',
    this.style = FavStyle.badge,
    this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final fav = AppScope.of(context).favorites;
    final saved = kind == FavKind.product ? fav.isProduct(id) : fav.isStore(id);
    final icon = Icon(
      saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
      size: style == FavStyle.badge ? 18 : 22,
      color: saved ? kHeart : (style == FavStyle.plain ? null : kInk),
    );
    final tip = saved ? 'Pasandida se hatayein' : 'Pasandida mein daalein';
    void tap() => toggleFavorite(context, kind: kind, id: id, name: name, onChanged: onChanged);

    switch (style) {
      case FavStyle.plain:
        return IconButton(icon: icon, tooltip: tip, onPressed: tap);
      case FavStyle.round:
        return Material(
          color: Colors.white.withValues(alpha: 0.92),
          shape: const CircleBorder(side: BorderSide(color: kBorder)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: tap,
            child: Tooltip(message: tip, child: SizedBox(width: 40, height: 40, child: icon)),
          ),
        );
      case FavStyle.badge:
        // dikhne mein 30, dabane ka hissa 40 (angootha aaram se lage)
        return Semantics(
          button: true,
          label: tip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: tap,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Center(
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.94),
                    shape: BoxShape.circle,
                    boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 4, offset: Offset(0, 1))],
                  ),
                  child: Center(child: icon),
                ),
              ),
            ),
          ),
        );
    }
  }
}
