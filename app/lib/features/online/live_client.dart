import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/api/api_client.dart';
import '../account/account.dart';

/// A text channel to the server, so tests can swap the real WebSocket.
abstract interface class LiveChannel {
  Stream<String> get messages;
  void send(String text);
  Future<void> close();
}

typedef LiveConnector = Future<LiveChannel> Function(Uri uri);

class _WebSocketChannel implements LiveChannel {
  _WebSocketChannel(this._ws);
  final WebSocketChannel _ws;

  @override
  Stream<String> get messages => _ws.stream.map((m) => m.toString());

  @override
  void send(String text) => _ws.sink.add(text);

  @override
  Future<void> close() =>
      _ws.sink.close().timeout(const Duration(seconds: 2), onTimeout: () {});
}

Future<LiveChannel> connectWebSocket(Uri uri) async {
  final ws = WebSocketChannel.connect(uri);
  await ws.ready;
  return _WebSocketChannel(ws);
}

enum LiveStatus { offline, connecting, online }

/// The live-play connection (see ADR 0005): keeps one WebSocket open while
/// signed in, reconnects with backoff, and after a reconnect re-joins the
/// games being shown and re-sends an open seek.
class LiveClient {
  LiveClient({
    required this.api,
    required this.baseUrl,
    LiveConnector? connector,
    this.maxBackoff = const Duration(seconds: 10),
  }) : _connect = connector ?? connectWebSocket;

  final ApiClient api;
  final String baseUrl;
  final LiveConnector _connect;
  final Duration maxBackoff;

  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final status = ValueNotifier(LiveStatus.offline);

  /// Server clock minus local clock (ms), from the server's timestamps.
  int serverOffsetMs = 0;

  LiveChannel? _channel;
  StreamSubscription<String>? _sub;
  final _joined = <String>{};
  ({String tc, bool rated})? _seek;
  bool _stopped = false;
  bool _started = false;
  int _attempt = 0;
  Timer? _retry;

  /// Every message from the server except pings.
  Stream<Map<String, dynamic>> get events => _events.stream;

  /// Messages about one game.
  Stream<Map<String, dynamic>> gameEvents(String gameId) => events.where(
    (m) =>
        m['gameId'] == gameId ||
        (m['t'] == 'state' && (m['game'] as Map?)?['id'] == gameId),
  );

  int get serverNow => DateTime.now().millisecondsSinceEpoch + serverOffsetMs;

  void start() {
    if (_started) return;
    _started = true;
    unawaited(_open());
  }

  Future<void> _open() async {
    if (_stopped) return;
    status.value = LiveStatus.connecting;
    try {
      final token = await api.freshAccessToken();
      if (token == null) throw StateError('signed out');
      final wsBase = baseUrl.replaceFirst(RegExp('^http'), 'ws');
      final channel = await _connect(
        Uri.parse('$wsBase/api/v1/ws')
            .replace(queryParameters: {'token': token}),
      );
      if (_stopped) {
        await channel.close();
        return;
      }
      _channel = channel;
      _sub = channel.messages.listen(
        _onText,
        onDone: _onClosed,
        onError: (Object _) => _onClosed(),
        cancelOnError: true,
      );
      _attempt = 0;
      status.value = LiveStatus.online;
      for (final id in _joined) {
        _write({'t': 'join', 'gameId': id});
      }
      final seek = _seek;
      if (seek != null) {
        _write({'t': 'seek', 'tc': seek.tc, 'rated': seek.rated});
      }
    } catch (_) {
      _scheduleRetry();
    }
  }

  void _onClosed() {
    _channel = null;
    _sub = null;
    if (_stopped) return;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    status.value = LiveStatus.offline;
    if (_stopped) return;
    final ms = (500 * (1 << _attempt.clamp(0, 5))).clamp(
      500,
      maxBackoff.inMilliseconds,
    );
    _attempt++;
    _retry?.cancel();
    _retry = Timer(Duration(milliseconds: ms), () => unawaited(_open()));
  }

  void _onText(String text) {
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    switch (msg['t']) {
      case 'ping':
        _write({'t': 'pong', 'at': msg['at']});
        return;
      case 'hello':
        _syncClock((msg['serverTime'] as num?)?.toInt());
      case 'state':
        final clock = (msg['game'] as Map?)?['clock'] as Map?;
        _syncClock((clock?['serverTime'] as num?)?.toInt());
      case 'gameStart' || 'seekCanceled':
        _seek = null;
    }
    _events.add(msg);
  }

  void _syncClock(int? serverTime) {
    if (serverTime == null) return;
    serverOffsetMs = serverTime - DateTime.now().millisecondsSinceEpoch;
  }

  void _write(Map<String, Object?> msg) {
    _channel?.send(jsonEncode(msg));
  }

  // ------------------------------------------------------------- actions

  void join(String gameId) {
    _joined.add(gameId);
    _write({'t': 'join', 'gameId': gameId});
  }

  void leave(String gameId) => _joined.remove(gameId);

  void seek(String tc, {required bool rated}) {
    _seek = (tc: tc, rated: rated);
    _write({'t': 'seek', 'tc': tc, 'rated': rated});
  }

  void cancelSeek() {
    _seek = null;
    _write({'t': 'cancelSeek'});
  }

  void move(String gameId, String uci, int ply) =>
      _write({'t': 'move', 'gameId': gameId, 'uci': uci, 'ply': ply});

  void resign(String gameId) => _write({'t': 'resign', 'gameId': gameId});

  void abort(String gameId) => _write({'t': 'abort', 'gameId': gameId});

  void draw(String gameId, String action) =>
      _write({'t': 'draw', 'gameId': gameId, 'action': action});

  void rematch(String gameId, String action) =>
      _write({'t': 'rematch', 'gameId': gameId, 'action': action});

  void chat(String gameId, String text) =>
      _write({'t': 'chat', 'gameId': gameId, 'text': text});

  Future<void> dispose() async {
    _stopped = true;
    _retry?.cancel();
    await _sub?.cancel();
    // Don't wait for the server's close frame (or for slow listeners).
    unawaited(_channel?.close().catchError((_) {}));
    status.value = LiveStatus.offline;
    unawaited(_events.close());
  }
}

/// How the app opens live connections (overridden in tests).
/// The signed-in user's id, or null.
final myUserIdProvider = Provider<String?>(
  (ref) => ref.watch(accountProvider.select((a) => a.profile?.id)),
);

final liveConnectorProvider = Provider<LiveConnector>(
  (ref) => connectWebSocket,
);

/// The live connection while signed in, `null` otherwise.
final liveClientProvider = Provider<LiveClient?>((ref) {
  final signedIn = ref.watch(accountProvider.select((a) => a.profile?.id));
  if (signedIn == null) return null;
  final client = LiveClient(
    api: ref.watch(apiClientProvider),
    baseUrl: ref.watch(apiUrlProvider),
    connector: ref.watch(liveConnectorProvider),
  )..start();
  ref.onDispose(client.dispose);
  return client;
});

/// All live events while signed in.
final liveEventsProvider = StreamProvider<Map<String, dynamic>>((ref) {
  final client = ref.watch(liveClientProvider);
  return client?.events ?? const Stream.empty();
});
