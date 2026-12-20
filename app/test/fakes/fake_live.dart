import 'dart:async';
import 'dart:convert';

import 'package:evilchess/features/online/live_client.dart';

/// A tiny stand-in for the live game server: it keeps games as plain maps
/// and answers the messages the app sends. Clocks never run, so widget
/// tests stay deterministic.
class FakeLiveServer {
  final channels = <FakeLiveChannel>[];
  final games = <String, Map<String, Object?>>{};

  /// Every message the app sent, oldest first.
  final received = <Map<String, dynamic>>[];

  /// When false, connecting fails (the server is down).
  bool up = true;

  Future<LiveChannel> connect(Uri uri) async {
    if (!up) throw Exception('server down');
    final c = FakeLiveChannel(this);
    channels.add(c);
    scheduleMicrotask(
      () => c.push({
        't': 'hello',
        'serverTime': DateTime.now().millisecondsSinceEpoch,
      }),
    );
    return c;
  }

  FakeLiveChannel? get _live => channels.where((c) => !c.closed).lastOrNull;

  void push(Map<String, Object?> msg) => _live?.push(msg);

  /// Messages of type [t] the app sent.
  List<Map<String, dynamic>> sent(String t) =>
      received.where((m) => m['t'] == t).toList();

  /// Starts a game and tells the app (like a pairing or accepted challenge).
  void startGame(
    String id, {
    required String whiteId,
    required String whiteName,
    required String blackId,
    required String blackName,
    String tc = '3+2',
    bool rated = true,
  }) {
    final ms = (double.parse(tc.split('+').first) * 60000).round();
    games[id] = {
      'id': id,
      'white': {'id': whiteId, 'name': whiteName, 'rating': 1500},
      'black': {'id': blackId, 'name': blackName, 'rating': 1600},
      'tc': tc,
      'perf': 'blitz',
      'rated': rated,
      'moves': <String>[],
      'status': 'started',
      'clock': {'white': ms, 'black': ms, 'running': false, 'serverTime': 0},
      'gone': <String, Object>{},
    };
    push({'t': 'gameStart', 'gameId': id});
  }

  void sendState(String id) => push({'t': 'state', 'game': games[id]});

  /// Changes a game and sends the new state.
  void update(String id, void Function(Map<String, Object?> g) change) {
    change(games[id]!);
    sendState(id);
  }

  void opponentMove(String id, String uci) =>
      update(id, (g) => (g['moves']! as List<String>).add(uci));

  void end(
    String id,
    String result,
    String termination, {
    Map<String, int>? diff,
  }) => update(id, (g) {
    g['status'] = 'ended';
    g['result'] = result;
    g['termination'] = termination;
    if (diff != null) g['ratingDiff'] = diff;
  });

  void _handle(Map<String, dynamic> m) {
    received.add(m);
    final id = m['gameId'] as String?;
    switch (m['t']) {
      case 'join':
        if (games.containsKey(id)) sendState(id!);
      case 'move':
        final g = games[id]!;
        final moves = g['moves']! as List<String>;
        if (m['ply'] != moves.length) {
          push({'t': 'error', 'code': 'stale', 'gameId': id});
          return;
        }
        update(id!, (g) => moves.add(m['uci'] as String));
      case 'seek':
        push({'t': 'seeking', 'tc': m['tc'], 'rated': m['rated']});
      case 'cancelSeek':
        push({'t': 'seekCanceled'});
      case 'chat':
        push({
          't': 'chat',
          'gameId': id,
          'from': 'Ada',
          'userId': 'me',
          'text': m['text'],
        });
    }
  }
}

class FakeLiveChannel implements LiveChannel {
  FakeLiveChannel(this.server);

  final FakeLiveServer server;
  final _in = StreamController<String>();
  bool closed = false;

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String text) =>
      server._handle(jsonDecode(text) as Map<String, dynamic>);

  void push(Map<String, Object?> msg) {
    if (!closed) _in.add(jsonEncode(msg));
  }

  /// The server drops this connection.
  Future<void> drop() async {
    closed = true;
    await _in.close();
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await _in.close();
  }
}
