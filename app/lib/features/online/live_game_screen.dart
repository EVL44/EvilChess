import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/chunky_button.dart';
import '../../l10n/app_localizations.dart';
import '../analysis/domain/position_key.dart';
import '../review/widgets/review_board.dart';
import 'live_client.dart';
import 'live_game.dart';
import 'live_game_controller.dart';
import 'social.dart';

/// A live game against a person: playing it, or watching it.
class LiveGameScreen extends ConsumerStatefulWidget {
  const LiveGameScreen({super.key, required this.gameId});

  final String gameId;

  @override
  ConsumerState<LiveGameScreen> createState() => _LiveGameScreenState();
}

class _LiveGameScreenState extends ConsumerState<LiveGameScreen> {
  bool _flipped = false;
  Timer? _ticker;

  LiveGameController get _ctrl =>
      ref.read(liveGameProvider(widget.gameId).notifier);

  @override
  void initState() {
    super.initState();
    // Redraw the clocks ten times a second.
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final v = ref.read(liveGameProvider(widget.gameId)).view;
      final counting =
          v != null &&
          !v.isOver &&
          (v.clockRunning ||
              v.firstMoveMs != null ||
              v.goneWhiteMs != null ||
              v.goneBlackMs != null);
      if (mounted && counting) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _confirmResign() async {
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l10n.resignConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('confirm-resign'),
            onPressed: () => Navigator.pop(c, true),
            child: Text(l10n.resign),
          ),
        ],
      ),
    );
    if (ok ?? false) _ctrl.resign();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(liveGameProvider(widget.gameId));
    final client = ref.watch(liveClientProvider);
    final myId = ref.watch(myUserIdProvider);

    ref.listen(liveGameProvider(widget.gameId), (prev, next) {
      final before = prev?.view?.moves.length ?? 0;
      if ((next.view?.moves.length ?? 0) > before) {
        unawaited(HapticFeedback.selectionClick());
      }
      if (next.error != null && next.error != prev?.error) {
        final err = next.error!;
        if (err != 'unknown_game') {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(l10n.moveRejected)));
        }
      }
    });

    final view = state.view;
    if (client == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(l10n.signInToPlayOnline)),
      );
    }
    if (view == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: state.error == 'unknown_game'
              ? Text(l10n.gameNotFound)
              : const CircularProgressIndicator(),
        ),
      );
    }

    final mySide = view.sideOf(myId);
    final baseSide = mySide ?? Side.white;
    final bottom = _flipped ? baseSide.opposite : baseSide;
    final now = client.serverNow;
    final playing = mySide != null && !view.isOver;

    final board = ReviewBoard(
      fen: view.position.fen,
      orientation: bottom,
      lastMoveUci: view.moves.lastOrNull,
      interactive: playing,
      player: mySide,
      onMove: (m) => _ctrl.move(m.uci),
      semanticLabel: l10n.boardLabel,
    );

    Widget bar(Side side) => _PlayerBar(
      player: view.player(side),
      side: side,
      clockMs: view.remainingMs(side, now),
      ticking: !view.isOver && view.clockRunning && view.turn == side,
      isMe: side == mySide,
    );

    final banners = <Widget>[
      ValueListenableBuilder(
        valueListenable: client.status,
        builder: (context, status, _) => status == LiveStatus.online
            ? const SizedBox.shrink()
            : _Banner(
                key: const Key('reconnecting'),
                icon: Icons.wifi_off_rounded,
                text: l10n.reconnecting,
              ),
      ),
      if (playing && view.firstMoveMs != null && view.turn == mySide)
        _Banner(
          icon: Icons.timer_outlined,
          text: l10n.firstMoveCountdown(
            ((view.firstMoveMs! - (now - view.serverTime)) / 1000).ceil().clamp(
              0,
              999,
            ),
          ),
        ),
      if (!view.isOver)
        for (final side in Side.values)
          if (side != mySide && _goneMs(view, side) != null)
            _Banner(
              icon: Icons.person_off_rounded,
              text: l10n.opponentLeft(
                view.player(side).name,
                ((kAbandonMs - _goneMs(view, side)! - (now - view.serverTime)) /
                        1000)
                    .ceil()
                    .clamp(0, 999),
              ),
            ),
    ];

    final drawOfferedToMe = playing && view.drawOffer == mySide.opposite.name;
    final panel = <Widget>[
      if (view.isOver)
        _GameOverCard(
          view: view,
          mySide: mySide,
          savedGameId: state.savedGameId,
          onRematch: _ctrl.rematch,
        ),
      if (drawOfferedToMe)
        _OfferCard(
          key: const Key('draw-offer'),
          text: l10n.opponentOffersDraw,
          onAccept: () => _ctrl.draw('accept'),
          onDecline: () => _ctrl.draw('decline'),
        ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(EcSpace.md),
          child: _MoveText(moves: view.moves),
        ),
      ),
      _ChatPanel(
        lines: state.chat,
        muted: state.chatMuted,
        canSend: mySide != null,
        onSend: _ctrl.chat,
        onToggleMute: _ctrl.toggleMute,
      ),
    ];

    final iOffered = playing && view.drawOffer == mySide.name;
    final controls = playing
        ? Wrap(
            alignment: WrapAlignment.center,
            spacing: EcSpace.sm,
            runSpacing: EcSpace.sm,
            children: [
              if (view.moves.length < 2)
                FilledButton.tonalIcon(
                  key: const Key('abort'),
                  onPressed: _ctrl.abort,
                  icon: const Icon(Icons.close_rounded),
                  label: Text(l10n.abort),
                )
              else
                FilledButton.tonalIcon(
                  key: const Key('offer-draw'),
                  onPressed: iOffered ? null : () => _ctrl.draw('offer'),
                  icon: const Icon(Icons.handshake_rounded),
                  label: Text(iOffered ? l10n.drawOfferSent : l10n.offerDraw),
                ),
              FilledButton.tonalIcon(
                key: const Key('resign'),
                onPressed: view.moves.length < 2 ? null : _confirmResign,
                icon: const Icon(Icons.flag_rounded),
                label: Text(l10n.resign),
              ),
            ],
          )
        : const SizedBox.shrink();

    final opponent = mySide == null ? null : view.player(mySide.opposite);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          '${view.tc} · ${view.rated ? l10n.rated : l10n.casual}'
          '${mySide == null ? ' · ${l10n.watching}' : ''}',
        ),
        actions: [
          IconButton(
            tooltip: l10n.flipBoard,
            icon: const Icon(Icons.swap_vert_rounded),
            onPressed: () => setState(() => _flipped = !_flipped),
          ),
          if (opponent != null)
            PopupMenuButton<String>(
              key: const Key('game-menu'),
              onSelected: (v) => switch (v) {
                'friend' => addFriend(context, ref, opponent.id),
                _ => showReportSheet(
                  context,
                  ref,
                  userId: opponent.id,
                  name: opponent.name,
                  gameId: view.id,
                ),
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'friend', child: Text(l10n.addFriend)),
                PopupMenuItem(
                  value: 'report',
                  child: Text(l10n.reportPlayer(opponent.name)),
                ),
              ],
            ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth >= 900) {
            final size = (c.maxHeight - 160).clamp(260.0, c.maxWidth * 0.55);
            return Padding(
              padding: const EdgeInsets.all(EcSpace.md),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: size,
                    child: Column(
                      children: [
                        bar(bottom.opposite),
                        const SizedBox(height: EcSpace.sm),
                        SizedBox(width: size, height: size, child: board),
                        const SizedBox(height: EcSpace.sm),
                        bar(bottom),
                      ],
                    ),
                  ),
                  const SizedBox(width: EcSpace.lg),
                  Expanded(
                    child: ListView(
                      children: [
                        ...banners,
                        ...panel,
                        const SizedBox(height: EcSpace.md),
                        controls,
                      ],
                    ),
                  ),
                ],
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(EcSpace.md),
            children: [
              ...banners,
              bar(bottom.opposite),
              const SizedBox(height: EcSpace.sm),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: c.maxWidth - 32),
                child: board,
              ),
              const SizedBox(height: EcSpace.sm),
              bar(bottom),
              const SizedBox(height: EcSpace.md),
              controls,
              const SizedBox(height: EcSpace.md),
              ...panel,
            ],
          );
        },
      ),
    );
  }

  /// How long [side] has been disconnected (at the snapshot's time).
  int? _goneMs(LiveGameView v, Side side) =>
      side == Side.white ? v.goneWhiteMs : v.goneBlackMs;
}

/// How long a player may be gone before losing (server default).
const kAbandonMs = 60000;

/// `m:ss`, or `s.t` in the last ten seconds.
String formatClock(int ms) {
  if (ms < 10000) {
    final tenths = (ms / 100).floor();
    return '${tenths ~/ 10}.${tenths % 10}';
  }
  final secs = (ms / 1000).ceil();
  final h = secs ~/ 3600;
  final m = (secs % 3600) ~/ 60;
  final s = (secs % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}

class _PlayerBar extends StatelessWidget {
  const _PlayerBar({
    required this.player,
    required this.side,
    required this.clockMs,
    required this.ticking,
    required this.isMe,
  });

  final LivePlayer player;
  final Side side;
  final int clockMs;
  final bool ticking;
  final bool isMe;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final palette = context.palette;
    final low = clockMs < 20000;
    final clockColor = ticking
        ? (low ? palette.hot : palette.brand)
        : palette.surfaceAlt;
    return Row(
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: side == Side.white
                  ? const Color(0xFFF5F2FF)
                  : const Color(0xFF2A2140),
              child: Icon(
                Icons.person_rounded,
                color: side == Side.white
                    ? const Color(0xFF2A2140)
                    : const Color(0xFFF5F2FF),
              ),
            ),
            PositionedDirectional(
              end: -2,
              bottom: -2,
              child: Semantics(
                label: player.online ? l10n.isOnline : null,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: player.online ? palette.zap : palette.inkMuted,
                    border: Border.all(
                      color: Theme.of(context).colorScheme.surface,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(width: EcSpace.sm),
        Flexible(
          child: Text(
            isMe ? '${player.name} (${l10n.you})' : player.name,
            style: text.titleSmall,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: EcSpace.sm),
        Text(
          player.ratingLabel,
          textDirection: TextDirection.ltr,
          style: text.labelMedium?.copyWith(color: palette.inkMuted),
        ),
        const Spacer(),
        AnimatedContainer(
          key: Key('clock-${side.name}'),
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(
            horizontal: EcSpace.md,
            vertical: EcSpace.xs,
          ),
          decoration: BoxDecoration(
            color: clockColor,
            borderRadius: BorderRadius.circular(EcRadii.sm),
          ),
          child: Text(
            formatClock(clockMs),
            textDirection: TextDirection.ltr,
            style: text.titleLarge?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
              color: ticking ? Colors.white : null,
            ),
          ),
        ),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({super.key, required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: EcSpace.sm),
    child: Material(
      color: context.palette.sun.withValues(alpha: 0.2),
      borderRadius: BorderRadius.circular(EcRadii.md),
      child: Padding(
        padding: const EdgeInsets.all(EcSpace.sm),
        child: Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: EcSpace.sm),
            Expanded(child: Text(text)),
          ],
        ),
      ),
    ),
  );
}

class _OfferCard extends StatelessWidget {
  const _OfferCard({
    super.key,
    required this.text,
    required this.onAccept,
    required this.onDecline,
  });

  final String text;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(EcSpace.md),
        child: Row(
          children: [
            Expanded(
              child: Text(text, style: Theme.of(context).textTheme.titleSmall),
            ),
            TextButton(onPressed: onDecline, child: Text(l10n.decline)),
            const SizedBox(width: EcSpace.xs),
            FilledButton(
              key: const Key('accept-offer'),
              onPressed: onAccept,
              child: Text(l10n.accept),
            ),
          ],
        ),
      ),
    );
  }
}

/// The moves so far as `1. e4 e5 2. Nf3 …`.
class _MoveText extends StatelessWidget {
  const _MoveText({required this.moves});
  final List<String> moves;

  @override
  Widget build(BuildContext context) {
    final sans = <String>[];
    Position pos = Chess.initial;
    for (final uci in moves) {
      final m = parseEngineUci(pos, uci);
      if (m == null) break;
      final (next, san) = pos.makeSan(m);
      sans.add(san);
      pos = next;
    }
    final buf = StringBuffer();
    for (var i = 0; i < sans.length; i++) {
      if (i.isEven) buf.write('${i ~/ 2 + 1}. ');
      buf.write('${sans[i]} ');
    }
    final textStyle = Theme.of(context).textTheme.bodyMedium;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Text(
        buf.isEmpty ? '–' : buf.toString().trim(),
        key: const Key('move-text'),
        textDirection: TextDirection.ltr,
        style: textStyle?.copyWith(height: 1.6),
      ),
    );
  }
}

class _ChatPanel extends StatefulWidget {
  const _ChatPanel({
    required this.lines,
    required this.muted,
    required this.canSend,
    required this.onSend,
    required this.onToggleMute,
  });

  final List<ChatLine> lines;
  final bool muted;
  final bool canSend;
  final ValueChanged<String> onSend;
  final VoidCallback onToggleMute;

  @override
  State<_ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<_ChatPanel> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _send() {
    widget.onSend(_field.text);
    _field.clear();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(EcSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(l10n.chat, style: text.titleSmall)),
                IconButton(
                  key: const Key('mute-chat'),
                  tooltip: widget.muted ? l10n.unmuteChat : l10n.muteChat,
                  icon: Icon(
                    widget.muted
                        ? Icons.speaker_notes_off_rounded
                        : Icons.speaker_notes_rounded,
                  ),
                  onPressed: widget.onToggleMute,
                ),
              ],
            ),
            if (widget.muted)
              Text(
                l10n.chatIsMuted,
                style: text.bodySmall?.copyWith(
                  color: context.palette.inkMuted,
                ),
              )
            else ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: ListView(
                  shrinkWrap: true,
                  reverse: true,
                  children: [
                    for (final line in widget.lines.reversed)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${line.from}: ',
                                style: text.labelLarge,
                              ),
                              TextSpan(text: line.text),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.canSend)
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const Key('chat-field'),
                        controller: _field,
                        maxLength: 140,
                        decoration: InputDecoration(
                          hintText: l10n.chatHint,
                          counterText: '',
                          isDense: true,
                        ),
                        onSubmitted: (_) => _send(),
                      ),
                    ),
                    IconButton(
                      key: const Key('chat-send'),
                      tooltip: l10n.send,
                      icon: const Icon(Icons.send_rounded),
                      onPressed: _send,
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GameOverCard extends ConsumerWidget {
  const _GameOverCard({
    required this.view,
    required this.mySide,
    required this.savedGameId,
    required this.onRematch,
  });

  final LiveGameView view;
  final Side? mySide;
  final String? savedGameId;
  final void Function(String action) onRematch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final palette = context.palette;
    final winner = switch (view.result) {
      '1-0' => Side.white,
      '0-1' => Side.black,
      _ => null,
    };
    final drawn = view.result == '1/2-1/2';
    final (String title, Color color, IconData icon) = view.aborted
        ? (l10n.gameAborted, palette.inkMuted, Icons.block_rounded)
        : mySide == null
        ? (
            drawn
                ? l10n.gameDrawn
                : winner == Side.white
                ? l10n.whiteWins
                : l10n.blackWins,
            palette.brand,
            Icons.emoji_events_rounded,
          )
        : drawn
        ? (l10n.gameDrawn, palette.sun, Icons.handshake_rounded)
        : winner == mySide
        ? (l10n.youWon, palette.zap, Icons.emoji_events_rounded)
        : (l10n.youLost, palette.hot, Icons.sentiment_dissatisfied_rounded);

    final why = switch (view.termination) {
      'checkmate' => l10n.endCheckmate,
      'resign' => l10n.endResignation,
      'timeout' => l10n.endTimeout,
      'stalemate' => l10n.endStalemate,
      'insufficient' => l10n.endInsufficient,
      'repetition' => l10n.endThreefold,
      'fiftyMoves' => l10n.endFiftyMoves,
      'agreement' => l10n.endAgreement,
      'abandoned' => l10n.endAbandoned,
      _ => null,
    };
    final diff = mySide == Side.white
        ? view.ratingDiffWhite
        : mySide == Side.black
        ? view.ratingDiffBlack
        : null;
    final myRating = mySide == null ? null : view.player(mySide!).rating;
    final rematchFromThem =
        mySide != null && view.rematchOffer == mySide!.opposite.name;
    final rematchFromMe = mySide != null && view.rematchOffer == mySide!.name;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(EcSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 36),
                const SizedBox(width: EcSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        key: const Key('game-result'),
                        style: text.headlineSmall?.copyWith(color: color),
                      ),
                      if (why != null)
                        Text(
                          '${view.result?.replaceAll('1/2', '½') ?? ''} · $why',
                          style: text.bodyMedium,
                        ),
                      if (diff != null && myRating != null)
                        Text(
                          l10n.ratingChange(
                            myRating + diff,
                            diff >= 0 ? '+$diff' : '$diff',
                          ),
                          key: const Key('rating-diff'),
                          style: text.labelLarge?.copyWith(
                            color: diff >= 0 ? palette.zap : palette.hot,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (rematchFromThem) ...[
              const SizedBox(height: EcSpace.sm),
              _OfferCard(
                key: const Key('rematch-offer'),
                text: l10n.opponentWantsRematch,
                onAccept: () => onRematch('accept'),
                onDecline: () => onRematch('decline'),
              ),
            ],
            const SizedBox(height: EcSpace.md),
            Wrap(
              spacing: EcSpace.sm,
              runSpacing: EcSpace.sm,
              children: [
                if (mySide != null && !view.aborted)
                  ChunkyButton(
                    key: const Key('review-game'),
                    label: l10n.reviewGame,
                    icon: Icons.insights_rounded,
                    onPressed: savedGameId == null
                        ? null
                        : () => context.push(Routes.review(savedGameId!)),
                  ),
                if (mySide != null && !rematchFromThem)
                  ChunkyButton(
                    key: const Key('rematch'),
                    label: rematchFromMe ? l10n.rematchOffered : l10n.rematch,
                    icon: Icons.replay_rounded,
                    onPressed: rematchFromMe ? null : () => onRematch('offer'),
                  ),
                OutlinedButton(
                  onPressed: () => context.canPop()
                      ? context.pop()
                      : context.go(Routes.play),
                  child: Text(l10n.navPlay),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
