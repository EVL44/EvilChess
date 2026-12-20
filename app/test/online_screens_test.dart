import 'dart:async';

import 'package:evilchess/core/api/api_client.dart';
import 'package:evilchess/core/router/app_router.dart';
import 'package:evilchess/features/games/data/game_repository.dart';
import 'package:evilchess/features/online/live_game_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'bot_screens_test.dart' show tapSquare;
import 'fakes/fake_api.dart';
import 'fakes/fake_live.dart';
import 'helpers.dart';

const me = 'user-ada@example.com';

/// Lets real async work run until [finder] matches, without waiting for
/// animations to settle (spinners never do).
Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 300; i++) {
    if (finder.evaluate().isNotEmpty) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(finder, findsWidgets);
}

/// Lets queued socket messages through.
Future<void> flush(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<(FakeApi, FakeLiveServer)> signedIn(
  WidgetTester tester, {
  Size size = phoneSize,
}) async {
  final api = FakeApi()
    ..users['ada@example.com'] = (password: 'x', name: 'Ada')
    ..signedInEmail = 'ada@example.com';
  final live = FakeLiveServer();
  await pumpEvilApp(
    tester,
    size: size,
    server: api.client(),
    live: live,
    tokens: MemoryTokenStore()..tokens = const Tokens('a', 'r'),
  );
  await pumpUntil(tester, find.text('Home'));
  return (api, live);
}

void startAsWhite(FakeLiveServer live, [String id = 'g1']) => live.startGame(
  id,
  whiteId: me,
  whiteName: 'Ada',
  blackId: 'bob',
  blackName: 'Bob',
);

void main() {
  testWidgets('signed out, the Play tab asks to sign in for online play', (
    tester,
  ) async {
    await pumpEvilApp(tester);
    containerOf(tester).read(appRouterProvider).go(Routes.play);
    await settleRealAsync(tester, rounds: 3);
    expect(find.byKey(const Key('lobby-sign-in')), findsOneWidget);
    expect(find.text('Play the bots'), findsOneWidget);
  });

  testWidgets('quick pairing: seek, get paired, play, lose on time', (
    tester,
  ) async {
    final (api, live) = await signedIn(tester, size: wideSize);
    containerOf(tester).read(appRouterProvider).go(Routes.play);
    await pumpUntil(tester, find.text('Blitz · 1612')); // my rating

    await tester.tap(find.byKey(const Key('pool-3+2')));
    await pumpUntil(tester, find.byKey(const Key('seeking')));
    expect(live.sent('seek').single, {'t': 'seek', 'tc': '3+2', 'rated': true});

    startAsWhite(live);
    await pumpUntil(tester, find.byKey(const Key('clock-white')));
    expect(find.text('Ada (You)'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('3:00'), findsNWidgets(2));
    expect(find.byKey(const Key('abort')), findsOneWidget);

    await tapSquare(tester, 'e2');
    await tapSquare(tester, 'e4');
    await flush(tester);
    expect(live.sent('move').single, {
      't': 'move',
      'gameId': 'g1',
      'uci': 'e2e4',
      'ply': 0,
    });

    live.opponentMove('g1', 'e7e5');
    await flush(tester);
    expect(find.text('1. e4 e5'), findsOneWidget);
    expect(find.byKey(const Key('offer-draw')), findsOneWidget);

    live.end('g1', '0-1', 'timeout', diff: {'white': -8, 'black': 8});
    await pumpUntil(tester, find.byKey(const Key('game-result')));
    expect(find.text('You lost'), findsOneWidget);
    expect(find.text('0-1 · Time out'), findsOneWidget);
    expect(find.text('Rating 1492 (-8)'), findsOneWidget);

    // Saved to my library, ready for review.
    final repo = containerOf(tester).read(gameRepositoryProvider);
    await tester.runAsync(() async {
      for (var i = 0; i < 50; i++) {
        if (await repo.getGame('evilchess:g1') != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    final saved = await tester.runAsync(() => repo.getGame('evilchess:g1'));
    expect(saved!.plies.map((p) => p.san), ['e4', 'e5']);
    expect(await tester.runAsync(() => repo.userSide('evilchess:g1')), 'white');
    expect(api.reports, isEmpty);
  });

  testWidgets('a premove is played as soon as the opponent moves', (
    tester,
  ) async {
    final (_, live) = await signedIn(tester);
    startAsWhite(live);
    await pumpUntil(tester, find.byKey(const Key('clock-white')));

    await tapSquare(tester, 'e2');
    await tapSquare(tester, 'e4');
    await flush(tester);
    // Black to move: queue Nf3.
    await tapSquare(tester, 'g1');
    await tapSquare(tester, 'f3');
    await flush(tester);
    expect(live.sent('move'), hasLength(1));

    live.opponentMove('g1', 'e7e5');
    await flush(tester);
    expect(live.sent('move').last, {
      't': 'move',
      'gameId': 'g1',
      'uci': 'g1f3',
      'ply': 2,
    });
  });

  testWidgets('draw offers, chat, mute and report', (tester) async {
    final (api, live) = await signedIn(tester, size: wideSize);
    startAsWhite(live);
    await pumpUntil(tester, find.byKey(const Key('clock-white')));
    live
      ..opponentMove('g1', 'e2e4')
      ..opponentMove('g1', 'e7e5')
      ..update('g1', (g) => g['drawOffer'] = 'black');
    await pumpUntil(tester, find.byKey(const Key('draw-offer')));
    expect(find.text('Your opponent offers a draw'), findsOneWidget);
    await tester.tap(find.byKey(const Key('accept-offer')));
    await flush(tester);
    expect(live.sent('draw').single['action'], 'accept');

    await tester.enterText(find.byKey(const Key('chat-field')), 'good game');
    await tester.tap(find.byKey(const Key('chat-send')));
    await flush(tester);
    expect(live.sent('chat').single['text'], 'good game');
    expect(find.text('Ada: good game', findRichText: true), findsOneWidget);

    await tester.tap(find.byKey(const Key('mute-chat')));
    await tester.pump();
    expect(find.text('Chat is muted.'), findsOneWidget);
    expect(find.text('Ada: good game', findRichText: true), findsNothing);

    await tester.tap(find.byKey(const Key('game-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Report Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reason-abuse')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('send-report')));
    await flush(tester);
    expect(api.reports.single, {
      'userId': 'bob',
      'gameId': 'g1',
      'reason': 'abuse',
    });
  });

  testWidgets('opening a challenge link and accepting it starts the game', (
    tester,
  ) async {
    final (api, live) = await signedIn(tester);
    api.challenges['ch9'] = {
      'id': 'ch9',
      'challenger': {'id': 'bob', 'name': 'Bob'},
      'tc': '10+0',
      'color': 'random',
      'rated': false,
      'status': 'open',
    };
    api.onAccept = (c) => live.startGame(
      c['gameId']! as String,
      whiteId: 'bob',
      whiteName: 'Bob',
      blackId: me,
      blackName: 'Ada',
      tc: '10+0',
      rated: false,
    );
    unawaited(
      containerOf(tester).read(appRouterProvider).push(Routes.challenge('ch9')),
    );
    await pumpUntil(tester, find.text('Bob challenges you'));
    expect(find.text('10+0 · Rapid · Casual'), findsOneWidget);

    await tester.tap(find.byKey(const Key('accept-challenge')));
    await pumpUntil(tester, find.byKey(const Key('clock-black')));
    await tester.pumpAndSettle();
    expect(find.text('10:00'), findsNWidgets(2));
    expect(find.text('Ada (You)'), findsOneWidget);
    expect(find.text('Bob challenges you'), findsNothing);
  });

  testWidgets('a friend\'s challenge pops up and can be accepted', (
    tester,
  ) async {
    final (api, live) = await signedIn(tester);
    api.challenges['ch3'] = {
      'id': 'ch3',
      'challenger': {'id': 'bob', 'name': 'Bob'},
      'tc': '5+3',
      'color': 'white',
      'rated': true,
      'status': 'open',
    };
    live.push({'t': 'challenge', 'challenge': api.challenges['ch3']});
    await pumpUntil(tester, find.byKey(const Key('incoming-challenge')));
    await tester.pump(const Duration(seconds: 1)); // slide in
    expect(find.text('Bob challenges you · 5+3'), findsOneWidget);
    await tester.tap(find.byType(SnackBarAction));
    await pumpUntil(tester, find.byKey(const Key('accept-challenge')));
  });

  testWidgets('challenge a friend by link: create, copy, then the game opens', (
    tester,
  ) async {
    final (api, live) = await signedIn(tester);
    containerOf(tester).read(appRouterProvider).go(Routes.play);
    await pumpUntil(tester, find.byKey(const Key('challenge-friend')));
    await tester.tap(find.byKey(const Key('challenge-friend')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tc-5+0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('create-challenge')));
    await pumpUntil(tester, find.byKey(const Key('challenge-link')));
    expect(api.challenges['ch1']!['tc'], '5+0');
    expect(find.text('https://evilchess.app/#/challenge/ch1'), findsOneWidget);

    // My friend accepted: the game opens and the sheet goes away.
    startAsWhite(live, 'game-ch1');
    await pumpUntil(tester, find.byKey(const Key('clock-white')));
    await flush(tester);
    expect(find.byKey(const Key('challenge-link')), findsNothing);
  });

  testWidgets('a dropped connection shows Reconnecting… then recovers', (
    tester,
  ) async {
    final (_, live) = await signedIn(tester);
    startAsWhite(live);
    await pumpUntil(tester, find.byKey(const Key('clock-white')));
    expect(find.byKey(const Key('reconnecting')), findsNothing);

    live.up = false;
    await tester.runAsync(() => live.channels.last.drop());
    await pumpUntil(tester, find.byKey(const Key('reconnecting')));

    live.up = true;
    for (var i = 0; i < 40 && live.channels.length < 2; i++) {
      await flush(tester);
    }
    await flush(tester);
    expect(find.byKey(const Key('reconnecting')), findsNothing);
    // It joined the game again on the new connection.
    expect(live.sent('join').length, greaterThanOrEqualTo(2));
    final ctrl = containerOf(tester).read(liveGameProvider('g1'));
    expect(ctrl.view?.id, 'g1');
  });

  testWidgets('profile shows my rating per speed', (tester) async {
    await signedIn(tester);
    containerOf(tester).read(appRouterProvider).go(Routes.profile);
    await pumpUntil(tester, find.byKey(const Key('game-ratings')));
    await flush(tester);
    expect(find.text('1612'), findsOneWidget);
    expect(find.text('14 games'), findsOneWidget);
  });
}
