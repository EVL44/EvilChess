import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/api/api_client.dart';
import '../../core/l10n/labels.dart';
import '../../core/router/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/chunky_button.dart';
import '../../l10n/app_localizations.dart';
import '../account/account.dart';
import '../account/error_text.dart';
import 'live_client.dart';
import 'social.dart';

/// The pairing I asked for, if any (`3+2`), as the server confirmed it.
class SeekController extends Notifier<String?> {
  @override
  String? build() {
    final client = ref.watch(liveClientProvider);
    if (client == null) return null;
    final sub = client.events.listen((m) {
      switch (m['t']) {
        case 'seeking':
          state = m['tc'] as String?;
        case 'seekCanceled' || 'gameStart':
          state = null;
      }
    });
    ref.onDispose(sub.cancel);
    return null;
  }

  void seek(String tc, {required bool rated}) {
    ref.read(liveClientProvider)?.seek(tc, rated: rated);
    state = tc;
  }

  void cancel() {
    ref.read(liveClientProvider)?.cancelSeek();
    state = null;
  }
}

final seekProvider = NotifierProvider<SeekController, String?>(
  SeekController.new,
);

/// Rated or casual, shared by quick pairing and challenges.
final ratedChoiceProvider = NotifierProvider<_RatedChoice, bool>(
  _RatedChoice.new,
);

class _RatedChoice extends Notifier<bool> {
  @override
  bool build() => true;
  void set(bool v) => state = v;
}

/// Top of the Play tab: quick pairing, challenges, friends, live games.
class OnlineLobby extends ConsumerWidget {
  const OnlineLobby({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final signedIn = ref.watch(myUserIdProvider) != null;
    if (!signedIn) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(EcSpace.md),
          child: Row(
            children: [
              Icon(Icons.public_rounded, color: context.palette.brand),
              const SizedBox(width: EcSpace.sm),
              Expanded(child: Text(l10n.signInToPlayOnline)),
              TextButton(
                key: const Key('lobby-sign-in'),
                onPressed: () => context.go(Routes.profile),
                child: Text(l10n.signInButton),
              ),
            ],
          ),
        ),
      );
    }

    final seeking = ref.watch(seekProvider);
    final rated = ref.watch(ratedChoiceProvider);
    final ratings = ref.watch(myRatingsProvider).value ?? const {};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(l10n.playOnline, style: text.headlineSmall)),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: true, label: Text(l10n.rated)),
                ButtonSegment(value: false, label: Text(l10n.casual)),
              ],
              selected: {rated},
              onSelectionChanged: (s) =>
                  ref.read(ratedChoiceProvider.notifier).set(s.single),
            ),
          ],
        ),
        const SizedBox(height: EcSpace.xs),
        Text(
          l10n.playOnlineBody,
          style: text.bodyMedium?.copyWith(color: context.palette.inkMuted),
        ),
        const SizedBox(height: EcSpace.sm),
        if (seeking != null)
          Card(
            key: const Key('seeking'),
            child: Padding(
              padding: const EdgeInsets.all(EcSpace.md),
              child: Row(
                children: [
                  const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                  const SizedBox(width: EcSpace.md),
                  Expanded(child: Text(l10n.seekingOpponent(seeking))),
                  TextButton(
                    key: const Key('cancel-seek'),
                    onPressed: ref.read(seekProvider.notifier).cancel,
                    child: Text(l10n.cancel),
                  ),
                ],
              ),
            ),
          )
        else
          LayoutBuilder(
            builder: (context, c) {
              final cols = c.maxWidth >= 700 ? 6 : 3;
              final w = (c.maxWidth - (cols - 1) * EcSpace.sm) / cols;
              return Wrap(
                spacing: EcSpace.sm,
                runSpacing: EcSpace.sm,
                children: [
                  for (final tc in kTimeControls)
                    SizedBox(
                      width: w,
                      child: _PoolButton(
                        tc: tc,
                        rating: ratings[perfOf(tc)],
                        onTap: () => ref
                            .read(seekProvider.notifier)
                            .seek(tc, rated: rated),
                      ),
                    ),
                ],
              );
            },
          ),
        const SizedBox(height: EcSpace.sm),
        Wrap(
          spacing: EcSpace.sm,
          runSpacing: EcSpace.sm,
          children: [
            FilledButton.tonalIcon(
              key: const Key('challenge-friend'),
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                showDragHandle: true,
                isScrollControlled: true,
                useSafeArea: true,
                builder: (_) => const ChallengeSheet(),
              ),
              icon: const Icon(Icons.link_rounded),
              label: Text(l10n.challengeFriend),
            ),
            const _OpenLinkField(),
          ],
        ),
        const SizedBox(height: EcSpace.lg),
        const _FriendsCard(),
        const SizedBox(height: EcSpace.sm),
        const _LiveGamesCard(),
      ],
    );
  }
}

class _PoolButton extends StatelessWidget {
  const _PoolButton({required this.tc, required this.onTap, this.rating});
  final String tc;
  final PerfRating? rating;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('pool-$tc'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: EcSpace.sm),
          child: Column(
            children: [
              Text(
                tc,
                textDirection: TextDirection.ltr,
                style: text.titleLarge,
              ),
              Text(
                rating == null
                    ? l10n.perf(perfOf(tc))
                    : '${l10n.perf(perfOf(tc))} · ${rating!.label}',
                style: text.labelSmall?.copyWith(
                  color: context.palette.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OpenLinkField extends StatefulWidget {
  const _OpenLinkField();

  @override
  State<_OpenLinkField> createState() => _OpenLinkFieldState();
}

class _OpenLinkFieldState extends State<_OpenLinkField> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _open() {
    final id = challengeIdFrom(_c.text);
    if (id == null) return;
    _c.clear();
    context.push(Routes.challenge(id));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SizedBox(
      width: 300,
      child: TextField(
        key: const Key('challenge-link-field'),
        controller: _c,
        decoration: InputDecoration(
          hintText: l10n.openChallengeHint,
          isDense: true,
          suffixIcon: IconButton(
            tooltip: l10n.open,
            icon: const Icon(Icons.arrow_forward_rounded),
            onPressed: _open,
          ),
        ),
        onSubmitted: (_) => _open(),
      ),
    );
  }
}

/// Make a challenge: an open link (with QR code) or one aimed at a friend.
class ChallengeSheet extends ConsumerStatefulWidget {
  const ChallengeSheet({super.key, this.friend});

  final Friend? friend;

  @override
  ConsumerState<ChallengeSheet> createState() => _ChallengeSheetState();
}

class _ChallengeSheetState extends ConsumerState<ChallengeSheet> {
  String _tc = '10+0';
  String _color = 'random';
  Challenge? _made;
  String? _error;
  bool _busy = false;
  late final ApiClient _api = ref.read(apiClientProvider);

  Future<void> _create() async {
    setState(() => _busy = true);
    try {
      final c = await createChallenge(
        _api,
        tc: _tc,
        rated: ref.read(ratedChoiceProvider),
        color: _color,
        toUserId: widget.friend?.id,
      );
      setState(() => _made = c);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = friendlyError(AppLocalizations.of(context), e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    // Closing the sheet before anyone accepted withdraws the challenge.
    final made = _made;
    if (made != null) {
      // The game may have started meanwhile: then this is a no-op.
      unawaited(
        _api.delete('/api/v1/challenges/${made.id}').catchError((_) => null),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    // The game started (my friend accepted): this sheet is done.
    ref.listen(liveEventsProvider, (_, next) {
      if (next.value?['t'] == 'gameStart' && mounted) {
        _made = null;
        // Only this sheet: the game screen may already be on top of it.
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      }
    });
    final made = _made;
    return Padding(
      padding: const EdgeInsets.fromLTRB(EcSpace.lg, 0, EcSpace.lg, EcSpace.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.friend == null
                ? l10n.challengeFriend
                : '${l10n.challenge} ${widget.friend!.name}',
            style: text.headlineSmall,
          ),
          const SizedBox(height: EcSpace.md),
          if (made == null) ...[
            Text(l10n.timeControl, style: text.titleSmall),
            const SizedBox(height: EcSpace.xs),
            Wrap(
              spacing: EcSpace.xs,
              runSpacing: EcSpace.xs,
              children: [
                for (final tc in kTimeControls)
                  ChoiceChip(
                    key: Key('tc-$tc'),
                    label: Text(tc, textDirection: TextDirection.ltr),
                    selected: tc == _tc,
                    onSelected: (_) => setState(() => _tc = tc),
                  ),
              ],
            ),
            const SizedBox(height: EcSpace.md),
            Text(l10n.playAs, style: text.titleSmall),
            const SizedBox(height: EcSpace.xs),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'white', label: Text(l10n.white)),
                ButtonSegment(value: 'random', label: Text(l10n.randomSide)),
                ButtonSegment(value: 'black', label: Text(l10n.black)),
              ],
              selected: {_color},
              onSelectionChanged: (s) => setState(() => _color = s.single),
            ),
            if (_error != null) ...[
              const SizedBox(height: EcSpace.sm),
              Text(_error!, style: TextStyle(color: context.palette.hot)),
            ],
            const SizedBox(height: EcSpace.md),
            ChunkyButton(
              key: const Key('create-challenge'),
              label: widget.friend == null
                  ? l10n.createChallenge
                  : l10n.challenge,
              icon: Icons.bolt_rounded,
              expand: true,
              onPressed: _busy ? null : _create,
            ),
          ] else ...[
            if (widget.friend == null) ...[
              Text(l10n.challengeLinkHelp),
              const SizedBox(height: EcSpace.md),
              Center(
                child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(EcSpace.sm),
                  child: QrImageView(data: challengeLink(made.id), size: 180),
                ),
              ),
              const SizedBox(height: EcSpace.sm),
              SelectableText(
                challengeLink(made.id),
                key: const Key('challenge-link'),
                textAlign: TextAlign.center,
                textDirection: TextDirection.ltr,
              ),
              const SizedBox(height: EcSpace.sm),
              FilledButton.tonalIcon(
                key: const Key('copy-link'),
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: challengeLink(made.id)),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(l10n.linkCopied)));
                  }
                },
                icon: const Icon(Icons.copy_rounded),
                label: Text(l10n.copyLink),
              ),
              const SizedBox(height: EcSpace.md),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: EcSpace.sm),
                Flexible(child: Text(l10n.waitingForFriend)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _FriendsCard extends ConsumerWidget {
  const _FriendsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final friends = ref.watch(friendsProvider).value ?? const [];
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: EcSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: EcSpace.md),
              child: Row(
                children: [
                  Expanded(child: Text(l10n.friends, style: text.titleMedium)),
                  IconButton(
                    tooltip: l10n.syncNow,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () => ref.invalidate(friendsProvider),
                  ),
                ],
              ),
            ),
            if (friends.isEmpty)
              Padding(
                padding: const EdgeInsets.all(EcSpace.md),
                child: Text(
                  l10n.noFriends,
                  style: text.bodyMedium?.copyWith(
                    color: context.palette.inkMuted,
                  ),
                ),
              ),
            for (final f in friends)
              ListTile(
                key: Key('friend-${f.id}'),
                leading: _PresenceDot(online: f.online),
                title: Text(f.name),
                subtitle: Text(
                  f.playing != null
                      ? l10n.isPlaying
                      : f.online
                      ? l10n.isOnline
                      : '',
                ),
                trailing: Wrap(
                  spacing: EcSpace.xs,
                  children: [
                    if (f.playing != null)
                      TextButton(
                        onPressed: () =>
                            context.push(Routes.liveGame(f.playing!)),
                        child: Text(l10n.watch),
                      ),
                    FilledButton.tonal(
                      key: Key('challenge-${f.id}'),
                      onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        showDragHandle: true,
                        isScrollControlled: true,
                        useSafeArea: true,
                        builder: (_) => ChallengeSheet(friend: f),
                      ),
                      child: Text(l10n.challenge),
                    ),
                    PopupMenuButton<String>(
                      onSelected: (_) => removeFriend(ref, f.id),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'remove',
                          child: Text(l10n.removeFriend),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PresenceDot extends StatelessWidget {
  const _PresenceDot({required this.online});
  final bool online;

  @override
  Widget build(BuildContext context) => Container(
    width: 12,
    height: 12,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: online ? context.palette.zap : context.palette.inkMuted,
    ),
  );
}

class _LiveGamesCard extends ConsumerWidget {
  const _LiveGamesCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final games = ref.watch(liveGamesProvider).value ?? const [];
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: EcSpace.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: EcSpace.md),
              child: Row(
                children: [
                  Expanded(
                    child: Text(l10n.watchLive, style: text.titleMedium),
                  ),
                  IconButton(
                    tooltip: l10n.syncNow,
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () => ref.invalidate(liveGamesProvider),
                  ),
                ],
              ),
            ),
            if (games.isEmpty)
              Padding(
                padding: const EdgeInsets.all(EcSpace.md),
                child: Text(
                  l10n.noLiveGames,
                  style: text.bodyMedium?.copyWith(
                    color: context.palette.inkMuted,
                  ),
                ),
              ),
            for (final g in games.take(8))
              ListTile(
                key: Key('live-${g['id']}'),
                leading: const Icon(Icons.visibility_rounded),
                title: Text(
                  '${(g['white'] as Map)['name']} (${(g['white'] as Map)['rating']})'
                  ' – ${(g['black'] as Map)['name']} (${(g['black'] as Map)['rating']})',
                ),
                subtitle: Text(
                  '${g['tc']} · ${l10n.perf('${g['perf']}')}',
                  textDirection: TextDirection.ltr,
                ),
                onTap: () => context.push(Routes.liveGame('${g['id']}')),
              ),
          ],
        ),
      ),
    );
  }
}
