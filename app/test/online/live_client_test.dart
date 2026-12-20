import 'dart:async';
import 'dart:convert';

import 'package:dartchess/dartchess.dart';
import 'package:evilchess/core/api/api_client.dart';
import 'package:evilchess/features/games/domain/game_record.dart';
import 'package:evilchess/features/online/live_client.dart';
import 'package:evilchess/features/online/live_game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// One fake socket: what the client sent, and a way to push server messages.
class FakeChannel implements LiveChannel {
  final _in = StreamController<String>();
  final sent = <Map<String, dynamic>>[];

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String text) => sent.add(jsonDecode(text) as Map<String, dynamic>);

  void push(Map<String, Object?> msg) => _in.add(jsonEncode(msg));

  /// The server drops the connection.
  Future<void> drop() => _in.close();

  @override
  Future<void> close() async {
    if (!_in.isClosed) await _in.close();
  }
}

/// A non-expired JWT (only `exp` matters to the client).
String jwt() {
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 900;
  String b64(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${b64({'alg': 'HS256'})}.${b64({'exp': exp})}.sig';
}

Map<String, Object?> snapshot({
  List<String> moves = const [],
  int white = 180000,
  int black = 180000,
  bool running = false,
  int serverTime = 1000,
  String status = 'started',
}) => {
  'id': 'g1',
  'white': {'id': 'u-w', 'name': 'Ada', 'rating': 1500, 'provisional': true},
  'black': {'id': 'u-b', 'name': 'Bob', 'rating': 1600},
  'tc': '3+2',
  'perf': 'blitz',
  'rated': true,
  'moves': moves,
  'status': status,
  'clock': {
    'white': white,
    'black': black,
    'running': running,
    'serverTime': serverTime,
  },
  'gone': <String, Object>{},
};

void main() {
  group('LiveClient', () {
    late List<FakeChannel> channels;
    late List<Uri> uris;
    late LiveClient client;

    setUp(() {
      channels = [];
      uris = [];
      client = LiveClient(
        api: ApiClient(
          baseUrl: 'http://api.test',
          httpClient: MockClient((_) async => http.Response('{}', 500)),
          store: MemoryTokenStore()..tokens = Tokens(jwt(), 'refresh'),
        ),
        baseUrl: 'http://api.test',
        connector: (uri) async {
          uris.add(uri);
          final c = FakeChannel();
          channels.add(c);
          return c;
        },
      );
    });
    tearDown(() => client.dispose());

    Future<void> settle([int ms = 20]) =>
        Future<void>.delayed(Duration(milliseconds: ms));

    test('connects with the token, answers pings, syncs the clock', () async {
      client.start();
      await settle();
      expect(client.status.value, LiveStatus.online);
      expect(uris.single.scheme, 'ws');
      expect(uris.single.path, '/api/v1/ws');
      expect(uris.single.queryParameters['token'], isNotEmpty);

      final serverTime = DateTime.now().millisecondsSinceEpoch + 5000;
      channels.single.push({'t': 'hello', 'serverTime': serverTime});
      channels.single.push({'t': 'ping', 'at': 42});
      await settle();
      expect(client.serverOffsetMs, closeTo(5000, 200));
      expect(channels.single.sent, [
        {'t': 'pong', 'at': 42},
      ]);
    });

    test(
      'after a dropped connection it reconnects, re-joins and re-seeks',
      () async {
        client.start();
        await settle();
        client.join('g1');
        client.seek('3+2', rated: true);
        expect(channels.first.sent.map((m) => m['t']), ['join', 'seek']);

        await channels.first.drop();
        await settle();
        expect(client.status.value, LiveStatus.offline);
        await settle(700); // first retry after 500 ms
        expect(client.status.value, LiveStatus.online);
        expect(channels, hasLength(2));
        expect(channels.last.sent, [
          {'t': 'join', 'gameId': 'g1'},
          {'t': 'seek', 'tc': '3+2', 'rated': true},
        ]);

        // Once the game starts the seek is done: not re-sent next time.
        channels.last.push({'t': 'gameStart', 'gameId': 'g2'});
        await settle();
        await channels.last.drop();
        await settle(1200);
        expect(channels.last.sent.map((m) => m['t']), ['join']);
      },
    );

    test('gameEvents only passes that game\'s messages', () async {
      client.start();
      await settle();
      final got = <String>[];
      final sub = client.gameEvents('g1').listen((m) => got.add('${m['t']}'));
      channels.single
        ..push({'t': 'state', 'game': snapshot()})
        ..push({'t': 'chat', 'gameId': 'g1', 'text': 'hi'})
        ..push({'t': 'chat', 'gameId': 'other', 'text': 'no'})
        ..push({'t': 'gameStart', 'gameId': 'zz'});
      await settle();
      expect(got, ['state', 'chat']);
      await sub.cancel();
    });
  });

  group('LiveGameView', () {
    test('parses a snapshot and knows who is who', () {
      final v = LiveGameView.fromJson(snapshot(moves: ['e2e4']).cast());
      expect(v.white.name, 'Ada');
      expect(v.white.ratingLabel, '1500?');
      expect(v.black.ratingLabel, '1600');
      expect(v.turn, Side.black);
      expect(v.sideOf('u-b'), Side.black);
      expect(v.sideOf('someone'), isNull);
      expect(v.increment, 2000);
    });

    test('interpolates the running clock of the side to move', () {
      final v = LiveGameView.fromJson(
        snapshot(
          moves: ['e2e4', 'e7e5'],
          white: 60000,
          running: true,
          serverTime: 1000,
        ).cast(),
      );
      expect(v.remainingMs(Side.white, 4000), 57000);
      expect(v.remainingMs(Side.black, 4000), 180000, reason: 'not to move');
      expect(v.remainingMs(Side.white, 999999), 0);
    });

    test('a local move charges time and adds the increment', () {
      final v = LiveGameView.fromJson(
        snapshot(
          moves: ['e2e4', 'e7e5'],
          white: 60000,
          running: true,
          serverTime: 1000,
        ).cast(),
      );
      final after = v.withMove('g1f3', 4000);
      expect(after.moves, ['e2e4', 'e7e5', 'g1f3']);
      expect(after.clockWhite, 60000 - 3000 + 2000);
      expect(after.turn, Side.black);
    });
  });

  test('a finished online game becomes a library game', () {
    final r = onlineGameRecord(
      gameId: 'abc123',
      moves: ['e2e4', 'e7e5', 'f1c4', 'b8c6', 'd1h5', 'g8f6', 'h5f7'],
      white: 'Ada',
      black: 'Bob',
      whiteRating: 1500,
      blackRating: 1600,
      result: '1-0',
      termination: 'checkmate',
      tc: '3+2',
    )!;
    expect(r.id, 'evilchess:abc123');
    expect(r.source, GameSource.evilchess);
    expect(r.plies.map((p) => p.san).last, 'Qxf7#');
    expect(r.whiteElo, 1500);
    expect(r.speed, GameSpeed.blitz);
    expect(r.result, '1-0');
  });
}
