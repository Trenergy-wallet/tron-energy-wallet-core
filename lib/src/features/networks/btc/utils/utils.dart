import 'dart:convert';

import 'package:tr_logger/tr_logger.dart';

/// Maximum OP_RETURN payload accepted by the default relay policy
const _maxOpReturnBytes = 80;

/// Check and prepare a message for sending via OP_RETURN on the BTC network
///
/// A message longer than 80 bytes (UTF-8) is truncated on a character
/// boundary: the result encodes to at most 80 bytes
String? convertMessageForOpReturn(String? message, [TRLogger? logger]) {
  if (message == null || message.isEmpty) return null;

  final bytes = utf8.encode(message);
  if (bytes.length <= _maxOpReturnBytes) return message;

  // Don't cut a character in half: step back from continuation bytes
  // (10xxxxxx) to the first byte of the character
  var end = _maxOpReturnBytes;
  while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
    end--;
  }
  (logger ?? InAppLogger()).logInfoMessage(
    'convertMessageForOpReturn',
    'The message was truncated to $end bytes',
  );
  return utf8.decode(bytes.sublist(0, end));
}
