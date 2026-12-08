// Two real app clients against a running server. Skipped unless
// EVILCHESS_E2E is set to the server's URL, e.g.
//   $env:EVILCHESS_E2E = "http://localhost:8080"; flutter test test/e2e
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:evilchess/core/api/api_client.dart';
import 'package:evilchess/features/online/live_client.dart';
import 'package:evilchess/features/online/live_game.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

final base = Platform.environment['EVILCHESS_E2E'];

Future<(ApiClient, String)> account(String name) async {
  final api = ApiClient(
    baseUrl: base!,
    httpClient: http.Client(),
    store: MemoryTokenStore(),
  );
  final email = '$name-${Random().nextInt(1 << 30)}@e2e.test';
  final json = await api.send(
    'POST',
    '/api/v1/auth/register',
    auth: false,
    body: {
      'email': email,
      'password': 'correct horse battery',
      'displayName': name,
    },
  ) as Map<String, dynamic>;
  await api.setTokens(
    Tokens(json['accessToken'] as String, json['refreshToken'] as String),
  );
  final me = await api.get('/api/v1/me') as Map<String, dynamic>;
  return (api, me['id'] as String);
}

Future<Map<String, dynamic>> next(
  StreamIterator<Map<String, dynamic>> it,
  bool Function(Map<String, dynamic>) test,
) async {
  while (await it.moveNext().timeout(const Duration(seconds: 15))) {
    if (test(it.current)) return it.current;
  }
  throw StateError('stream ended');
}

void main() {
  test(
    'two players get paired, play a mate, ratings move and the game syncs',
    () async {
      final (apiA, idA) = await account('Ada');
      final (apiB, idB) = await account('Bob');
      final a = LiveClient(
        api: apiA,
        baseUrl: base!,
        connector: connectWebSocket,
      );
      final b = LiveClient(
        api: apiB,
        baseUrl: base!,
        connector: connectWebSocket,
      );
      final ea = StreamIterator(a.events);
      final eb = StreamIterator(b.events);
      addTearDown(() async {
        await ea.cancel();
        await eb.cancel();
        await a.dispose();
        await b.dispose();
      });
      a.start();
      b.start();
      await next(ea, (m) => m['t'] == 'hello');
      await next(eb, (m) => m['t'] == 'hello');

      a.seek('3+2', rated: true);
      b.seek('3+2', rated: true);
      final start = await next(ea, (m) => m['t'] == 'gameStart');
      await next(eb, (m) => m['t'] == 'gameStart');
      final gameId = start['gameId'] as String;
      a.join(gameId);
      b.join(gameId);

      LiveGameView state(Map<String, dynamic> m) =>
          LiveGameView.fromJson((m['game'] as Map).cast());
      var view = state(await next(ea, (m) => m['t'] == 'state'));
      final white = view.sideOf(idA)!.name == 'white' ? a : b;
      final black = white == a ? b : a;
      expect({view.white.id, view.black.id}, {idA, idB});

      // Fool's mate, Black wins.
      const moves = ['f2f3', 'e7e5', 'g2g4', 'd8h4'];
      for (var i = 0; i < moves.length; i++) {
        (i.isEven ? white : black).move(gameId, moves[i], i);
        view = state(
          await next(
            ea,
            (m) =>
                m['t'] == 'state' &&
                ((m['game'] as Map)['moves'] as List).length == i + 1,
          ),
        );
      }
      if (!view.isOver) {
        view = state(
          await next(
            ea,
            (m) =>
                m['t'] == 'state' && (m['game'] as Map)['status'] != 'started',
          ),
        );
      }
      expect(view.result, '0-1');
      expect(view.termination, 'checkmate');
      expect(view.ratingDiffBlack, greaterThan(0));
      expect(view.ratingDiffWhite, lessThan(0));

      // Chat reaches the other player.
      white.chat(gameId, 'gg');
      final chat = await next(white == a ? eb : ea, (m) => m['t'] == 'chat');
      expect(chat['text'], 'gg');

      final ratings = await apiA.get('/api/v1/me/ratings') as Map;
      expect(ratings['blitz'], isNotNull);
    },
    skip: base == null ? 'set EVILCHESS_E2E to a running server' : false,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
