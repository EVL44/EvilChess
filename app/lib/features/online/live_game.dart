import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';

import '../analysis/domain/position_key.dart';
import '../games/domain/game_record.dart';
import '../games/domain/pgn_import.dart';
import '../games/domain/pgn_writer.dart';

@immutable
class LivePlayer {
  const LivePlayer({
    required this.id,
    required this.name,
    required this.rating,
    this.provisional = false,
    this.online = true,
  });

  factory LivePlayer.fromJson(Map<String, dynamic> j) => LivePlayer(
    id: j['id'] as String,
    name: j['name'] as String,
    rating: (j['rating'] as num).toInt(),
    provisional: j['provisional'] as bool? ?? false,
    online: j['online'] as bool? ?? true,
  );

  final String id;
  final String name;
  final int rating;
  final bool provisional;
  final bool online;

  String get ratingLabel => '$rating${provisional ? '?' : ''}';
}

/// One snapshot of a live game, as the server sent it.
@immutable
class LiveGameView {
  LiveGameView({
    required this.id,
    required this.white,
    required this.black,
    required this.tc,
    required this.perf,
    required this.rated,
    required this.moves,
    required this.status,
    required this.clockWhite,
    required this.clockBlack,
    required this.clockRunning,
    required this.serverTime,
    this.result,
    this.termination,
    this.firstMoveMs,
    this.drawOffer,
    this.rematchOffer,
    this.rematchGameId,
    this.ratingDiffWhite,
    this.ratingDiffBlack,
    this.goneWhiteMs,
    this.goneBlackMs,
  });

  factory LiveGameView.fromJson(Map<String, dynamic> j) {
    final clock = (j['clock'] as Map?)?.cast<String, dynamic>() ?? const {};
    final diff = (j['ratingDiff'] as Map?)?.cast<String, dynamic>();
    final gone = (j['gone'] as Map?)?.cast<String, dynamic>() ?? const {};
    return LiveGameView(
      id: j['id'] as String,
      white: LivePlayer.fromJson((j['white'] as Map).cast<String, dynamic>()),
      black: LivePlayer.fromJson((j['black'] as Map).cast<String, dynamic>()),
      tc: j['tc'] as String,
      perf: j['perf'] as String? ?? 'blitz',
      rated: j['rated'] as bool? ?? false,
      moves: (j['moves'] as List? ?? const []).cast<String>(),
      status: j['status'] as String,
      result: j['result'] as String?,
      termination: j['termination'] as String?,
      clockWhite: (clock['white'] as num?)?.toInt() ?? 0,
      clockBlack: (clock['black'] as num?)?.toInt() ?? 0,
      clockRunning: clock['running'] as bool? ?? false,
      serverTime: (clock['serverTime'] as num?)?.toInt() ?? 0,
      firstMoveMs: (j['firstMoveMs'] as num?)?.toInt(),
      drawOffer: j['drawOffer'] as String?,
      rematchOffer: j['rematchOffer'] as String?,
      rematchGameId: j['rematchGameId'] as String?,
      ratingDiffWhite: (diff?['white'] as num?)?.toInt(),
      ratingDiffBlack: (diff?['black'] as num?)?.toInt(),
      goneWhiteMs: (gone['white'] as num?)?.toInt(),
      goneBlackMs: (gone['black'] as num?)?.toInt(),
    );
  }

  final String id;
  final LivePlayer white;
  final LivePlayer black;
  final String tc;
  final String perf;
  final bool rated;

  /// UCI moves.
  final List<String> moves;

  /// `started`, `ended` or `aborted`.
  final String status;
  final String? result;
  final String? termination;
  final int clockWhite;
  final int clockBlack;
  final bool clockRunning;
  final int serverTime;
  final int? firstMoveMs;

  /// `white` / `black`: who offered.
  final String? drawOffer;
  final String? rematchOffer;
  final String? rematchGameId;
  final int? ratingDiffWhite;
  final int? ratingDiffBlack;
  final int? goneWhiteMs;
  final int? goneBlackMs;

  bool get isOver => status != 'started';
  bool get aborted => status == 'aborted';

  late final Position position = () {
    Position p = Chess.initial;
    for (final uci in moves) {
      final m = parseEngineUci(p, uci);
      if (m == null) break;
      p = p.play(m);
    }
    return p;
  }();

  Side get turn => position.turn;

  /// The colour [userId] plays, or null for a spectator.
  Side? sideOf(String? userId) => userId == white.id
      ? Side.white
      : userId == black.id
      ? Side.black
      : null;

  LivePlayer player(Side side) => side == Side.white ? white : black;

  /// Clock for [side] now, interpolating from the server's last snapshot.
  int remainingMs(Side side, int serverNow) {
    final base = side == Side.white ? clockWhite : clockBlack;
    if (isOver || !clockRunning || turn != side) return base;
    return math.max(0, base - (serverNow - serverTime));
  }

  /// The same game with [uci] played locally (before the server confirms).
  LiveGameView withMove(String uci, int serverNow) {
    final mover = turn;
    final spent = clockRunning ? serverNow - serverTime : 0;
    final inc = increment;
    return LiveGameView(
      id: id,
      white: white,
      black: black,
      tc: tc,
      perf: perf,
      rated: rated,
      moves: [...moves, uci],
      status: status,
      clockWhite: mover == Side.white && clockRunning
          ? math.max(0, clockWhite - spent) + inc
          : clockWhite,
      clockBlack: mover == Side.black && clockRunning
          ? math.max(0, clockBlack - spent) + inc
          : clockBlack,
      // The opponent's clock runs once they have made their first move.
      clockRunning: moves.length + 1 >= 2,
      serverTime: serverNow,
      drawOffer: drawOffer == mover.opposite.name ? null : drawOffer,
    );
  }

  int get increment => (int.tryParse(tc.split('+').last) ?? 0) * 1000;
}

/// Turns a finished online game into a library game (id `evilchess:<id>`).
GameRecord? onlineGameRecord({
  required String gameId,
  required List<String> moves,
  required String white,
  required String black,
  required int whiteRating,
  required int blackRating,
  required String result,
  String? termination,
  String? tc,
  DateTime? playedAt,
}) {
  Position pos = Chess.initial;
  final sans = <String>[];
  for (final uci in moves) {
    final m = parseEngineUci(pos, uci);
    if (m == null) break;
    final (next, san) = pos.makeSan(m);
    sans.add(san);
    pos = next;
  }
  final at = (playedAt ?? DateTime.now()).toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final minutes = tc == null ? null : double.tryParse(tc.split('+').first);
  final seconds = tc == null ? null : int.tryParse(tc.split('+').last);
  final pgn = writePgn(
    headers: {
      'Event': 'evilchess online game',
      'Site': 'evilchess',
      'Date': '${at.year}.${two(at.month)}.${two(at.day)}',
      'UTCDate': '${at.year}.${two(at.month)}.${two(at.day)}',
      'UTCTime': '${two(at.hour)}:${two(at.minute)}:${two(at.second)}',
      'White': white,
      'Black': black,
      'WhiteElo': '$whiteRating',
      'BlackElo': '$blackRating',
      if (minutes != null && seconds != null)
        'TimeControl': '${(minutes * 60).round()}+$seconds',
      'Termination': ?termination,
    },
    sans: sans,
    result: result,
  );
  return parseSinglePgn(pgn, source: GameSource.evilchess, externalId: gameId);
}
