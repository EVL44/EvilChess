import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/account.dart';
import '../games/data/game_repository.dart';
import 'live_client.dart';
import 'live_game.dart';

@immutable
class ChatLine {
  const ChatLine({
    required this.from,
    required this.userId,
    required this.text,
  });

  final String from;
  final String userId;
  final String text;
}

@immutable
class LiveScreenState {
  const LiveScreenState({
    this.view,
    this.chat = const [],
    this.chatMuted = false,
    this.error,
    this.savedGameId,
  });

  final LiveGameView? view;
  final List<ChatLine> chat;
  final bool chatMuted;

  /// Last error code from the server (e.g. `illegal`).
  final String? error;

  /// Library id once the finished game was saved here.
  final String? savedGameId;

  LiveScreenState copyWith({
    LiveGameView? view,
    List<ChatLine>? chat,
    bool? chatMuted,
    String? Function()? error,
    String? savedGameId,
  }) => LiveScreenState(
    view: view ?? this.view,
    chat: chat ?? this.chat,
    chatMuted: chatMuted ?? this.chatMuted,
    error: error != null ? error() : this.error,
    savedGameId: savedGameId ?? this.savedGameId,
  );
}

/// One live game on screen (playing or watching).
class LiveGameController extends Notifier<LiveScreenState> {
  LiveGameController(this.gameId);

  final String gameId;
  StreamSubscription<Map<String, dynamic>>? _sub;
  bool _saving = false;

  LiveClient? get _client => ref.read(liveClientProvider);

  String? get myId => ref.read(accountProvider).profile?.id;

  @override
  LiveScreenState build() {
    final client = ref.watch(liveClientProvider);
    if (client != null) {
      _sub = client.gameEvents(gameId).listen(_onEvent);
      client.join(gameId);
    }
    ref.onDispose(() {
      _sub?.cancel();
      client?.leave(gameId);
    });
    return const LiveScreenState();
  }

  void _onEvent(Map<String, dynamic> msg) {
    switch (msg['t']) {
      case 'state':
        final view = LiveGameView.fromJson(
          (msg['game'] as Map).cast<String, dynamic>(),
        );
        state = state.copyWith(view: view, error: () => null);
        if (view.isOver && !view.aborted) unawaited(_saveToLibrary(view));
      case 'chat':
        final line = ChatLine(
          from: msg['from'] as String,
          userId: msg['userId'] as String,
          text: msg['text'] as String,
        );
        state = state.copyWith(chat: [...state.chat, line]);
      case 'error':
        // A rejected move: the server sends the real position right after.
        state = state.copyWith(error: () => msg['code'] as String?);
    }
  }

  /// My colour, or null when watching.
  Side? get mySide => state.view?.sideOf(myId);

  void move(String uci) {
    final v = state.view;
    final client = _client;
    if (v == null || client == null || v.isOver || v.turn != mySide) return;
    client.move(gameId, uci, v.moves.length);
    // Show it at once; the server's next state confirms or corrects it.
    state = state.copyWith(view: v.withMove(uci, client.serverNow));
  }

  void resign() => _client?.resign(gameId);
  void abort() => _client?.abort(gameId);
  void draw(String action) => _client?.draw(gameId, action);
  void rematch(String action) => _client?.rematch(gameId, action);

  void chat(String text) {
    if (text.trim().isEmpty) return;
    _client?.chat(gameId, text);
  }

  void toggleMute() => state = state.copyWith(chatMuted: !state.chatMuted);

  /// Puts a finished game I played into my library, ready to review.
  Future<void> _saveToLibrary(LiveGameView v) async {
    final side = v.sideOf(myId);
    if (side == null || _saving || state.savedGameId != null) return;
    _saving = true;
    final record = onlineGameRecord(
      gameId: v.id,
      moves: v.moves,
      white: v.white.name,
      black: v.black.name,
      whiteRating: v.white.rating,
      blackRating: v.black.rating,
      result: v.result ?? '*',
      termination: v.termination,
      tc: v.tc,
    );
    if (record == null) return;
    final repo = ref.read(gameRepositoryProvider);
    await repo.addGames([record]);
    await repo.setUserSide(record.id, side.name);
    state = state.copyWith(savedGameId: record.id);
  }
}

final liveGameProvider = NotifierProvider.autoDispose
    .family<LiveGameController, LiveScreenState, String>(
      LiveGameController.new,
    );
