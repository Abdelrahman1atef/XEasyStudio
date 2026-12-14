import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../workbench/tool_launcher.dart';

/// A JSON-RPC error answer from the server.
class LspException implements Exception {
  LspException(this.code, this.message);
  final int code;
  final String message;

  /// The request was cancelled or the content changed meanwhile.
  bool get cancelled => code == -32800 || code == -32801;

  @override
  String toString() => 'Language server error $code: $message';
}

/// Splits a byte stream into LSP messages (`Content-Length` framing).
class LspFrameReader {
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  /// Adds [bytes]; returns the complete message bodies they finish.
  List<String> add(List<int> bytes) {
    _buffer.add(bytes);
    if (_pending.isNotEmpty) {
      final merged = BytesBuilder(copy: false)
        ..add(_pending)
        ..add(_buffer.takeBytes());
      _pending = merged.takeBytes();
    } else {
      _pending = _buffer.takeBytes();
    }
    final messages = <String>[];
    while (true) {
      final headerEnd = _indexOfHeaderEnd(_pending);
      if (headerEnd < 0) break;
      final header = ascii.decode(
        _pending.sublist(0, headerEnd),
        allowInvalid: true,
      );
      var length = -1;
      for (final line in header.split('\r\n')) {
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        if (line.substring(0, colon).trim().toLowerCase() == 'content-length') {
          length = int.tryParse(line.substring(colon + 1).trim()) ?? -1;
        }
      }
      final bodyStart = headerEnd + 4;
      if (length < 0) {
        // A broken header: drop it and resynchronise on the next one.
        _pending = _pending.sublist(bodyStart);
        continue;
      }
      if (_pending.length < bodyStart + length) break;
      messages.add(
        utf8.decode(
          _pending.sublist(bodyStart, bodyStart + length),
          allowMalformed: true,
        ),
      );
      _pending = _pending.sublist(bodyStart + length);
    }
    return messages;
  }

  static int _indexOfHeaderEnd(Uint8List data) {
    for (var i = 0; i + 3 < data.length; i++) {
      if (data[i] == 13 &&
          data[i + 1] == 10 &&
          data[i + 2] == 13 &&
          data[i + 3] == 10) {
        return i;
      }
    }
    return -1;
  }

  /// [json] framed for the wire.
  static List<int> frame(Object? json) {
    final body = utf8.encode(jsonEncode(json));
    return [...ascii.encode('Content-Length: ${body.length}\r\n\r\n'), ...body];
  }
}

/// One server-to-client message without an id.
class LspNotification {
  const LspNotification(this.method, this.params);
  final String method;
  final Object? params;
}

/// JSON-RPC 2.0 over a language server's stdin/stdout.
class JsonRpcConnection {
  JsonRpcConnection(this.process, {this.onRequest}) {
    _subscription = process.stdout.listen(
      _onBytes,
      onDone: _onClosed,
      onError: (Object _) => _onClosed(),
    );
    // stderr is drained so the server never blocks on a full pipe.
    process.stderr.listen((_) {}, onError: (Object _) {});
  }

  final ToolProcess process;

  /// Answers a request the server sends (`workspace/configuration`, …).
  final Future<Object?> Function(String method, Object? params)? onRequest;

  final _reader = LspFrameReader();
  final Map<int, Completer<Object?>> _pending = {};
  final _notifications = StreamController<LspNotification>.broadcast();
  late final StreamSubscription<List<int>> _subscription;
  int _nextId = 1;
  bool _closed = false;

  Stream<LspNotification> get notifications => _notifications.stream;
  bool get closed => _closed;

  Future<Object?> request(
    String method,
    Object? params, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (_closed) {
      return Future.error(LspException(-32099, 'The language server stopped.'));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _send({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': ?params});
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        notify(r'$/cancelRequest', {'id': id});
        throw LspException(-32800, '$method timed out.');
      },
    );
  }

  void notify(String method, Object? params) {
    if (_closed) return;
    _send({'jsonrpc': '2.0', 'method': method, 'params': ?params});
  }

  void _send(Map<String, Object?> message) =>
      process.write(LspFrameReader.frame(message));

  void _onBytes(List<int> bytes) {
    for (final body in _reader.add(bytes)) {
      Object? message;
      try {
        message = jsonDecode(body);
      } on FormatException {
        continue;
      }
      if (message is! Map) continue;
      final id = message['id'];
      final method = message['method'];
      if (method is String) {
        if (id != null) {
          unawaited(_answer(id, method, message['params']));
        } else {
          _notifications.add(LspNotification(method, message['params']));
        }
      } else if (id is int) {
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) continue;
        final error = message['error'];
        if (error is Map) {
          completer.completeError(
            LspException(
              error['code'] is int ? error['code'] as int : -1,
              '${error['message'] ?? 'Unknown error'}',
            ),
          );
        } else {
          completer.complete(message['result']);
        }
      }
    }
  }

  Future<void> _answer(Object id, String method, Object? params) async {
    try {
      final result =
          await (onRequest?.call(method, params) ?? Future<Object?>.value());
      _send({'jsonrpc': '2.0', 'id': id, 'result': result});
    } on Object catch (e) {
      _send({
        'jsonrpc': '2.0',
        'id': id,
        'error': {'code': -32603, 'message': '$e'},
      });
    }
  }

  void _onClosed() {
    if (_closed) return;
    _closed = true;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          LspException(-32099, 'The language server stopped.'),
        );
      }
    }
    _pending.clear();
    unawaited(_notifications.close());
  }

  Future<void> close() async {
    _onClosed();
    await _subscription.cancel();
  }
}
