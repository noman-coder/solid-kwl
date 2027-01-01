import 'package:flutter/material.dart';

import '../models/order.dart';
import '../utils.dart';

/// "Deliver kar diya?" ka confirm dialog. COD ho to cash yaad dilata hai.
Future<bool> confirmDeliver(BuildContext context, RiderOrder o) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Order #${o.orderNo} deliver?'),
      content: Text(o.isCod
          ? 'Customer se COD ${rs(o.total)} cash lena na bhulein.'
          : 'Online payment ho chuki hai - cash nahi lena.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Nahi')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Haan, deliver')),
      ],
    ),
  );
  return ok == true;
}

/// Customer se 4 hindson ka Delivery PIN. Cancel par null.
Future<String?> askDeliveryPin(BuildContext context, String message) {
  var pin = '';
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Delivery PIN'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          TextField(
            autofocus: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 28, letterSpacing: 10),
            onChanged: (v) => pin = v.trim(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (pin.length == 4) Navigator.pop(c, pin);
          },
          child: const Text('Deliver'),
        ),
      ],
    ),
  );
}
