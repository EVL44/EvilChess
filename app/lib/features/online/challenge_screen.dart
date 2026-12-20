import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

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

final _challengeProvider = FutureProvider.autoDispose.family<Challenge, String>(
  (ref, id) async => Challenge.fromJson(
    ((await ref.watch(apiClientProvider).get('/api/v1/challenges/$id')) as Map)
        .cast(),
  ),
);

/// Someone sent me a challenge link: see it and accept it.
class ChallengeScreen extends ConsumerStatefulWidget {
  const ChallengeScreen({super.key, required this.challengeId});

  final String challengeId;

  @override
  ConsumerState<ChallengeScreen> createState() => _ChallengeScreenState();
}

class _ChallengeScreenState extends ConsumerState<ChallengeScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _accept() async {
    setState(() => _busy = true);
    try {
      final gameId = await acceptChallenge(
        ref.read(apiClientProvider),
        widget.challengeId,
      );
      // The server's gameStart may already have opened the game.
      final route = Routes.liveGame(gameId);
      final router = ref.read(appRouterProvider);
      if (mounted &&
          router.routerDelegate.currentConfiguration.uri.path != route) {
        unawaited(router.pushReplacement(route));
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = friendlyError(AppLocalizations.of(context), e);
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final me = ref.watch(myUserIdProvider);
    final challenge = ref.watch(_challengeProvider(widget.challengeId));
    return Scaffold(
      appBar: AppBar(title: Text(l10n.challenge)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(EcSpace.lg),
            child: switch (challenge) {
              AsyncData(:final value) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    size: 56,
                    color: context.palette.brand,
                  ),
                  const SizedBox(height: EcSpace.sm),
                  Text(
                    l10n.challengeFrom(value.challengerName),
                    textAlign: TextAlign.center,
                    style: text.headlineSmall,
                  ),
                  const SizedBox(height: EcSpace.xs),
                  Text(
                    '${value.tc} · ${l10n.perf(perfOf(value.tc))} · '
                    '${value.rated ? l10n.rated : l10n.casual}',
                    textAlign: TextAlign.center,
                    style: text.titleMedium,
                  ),
                  const SizedBox(height: EcSpace.lg),
                  if (!value.open)
                    Text(l10n.challengeGone, textAlign: TextAlign.center)
                  else if (me == null) ...[
                    Text(l10n.signInToPlayOnline, textAlign: TextAlign.center),
                    const SizedBox(height: EcSpace.md),
                    FilledButton(
                      onPressed: () => context.go(Routes.profile),
                      child: Text(l10n.signInButton),
                    ),
                  ] else if (me == value.challengerId)
                    Text(l10n.ownChallenge, textAlign: TextAlign.center)
                  else
                    ChunkyButton(
                      key: const Key('accept-challenge'),
                      label: l10n.acceptChallenge,
                      icon: Icons.play_arrow_rounded,
                      expand: true,
                      onPressed: _busy ? null : _accept,
                    ),
                  if (_error != null) ...[
                    const SizedBox(height: EcSpace.sm),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.palette.hot),
                    ),
                  ],
                ],
              ),
              AsyncError() => Text(
                l10n.challengeGone,
                textAlign: TextAlign.center,
              ),
              _ => const CircularProgressIndicator(),
            },
          ),
        ),
      ),
    );
  }
}

/// Reacts to live events anywhere in the app: a game that starts opens
/// its screen; a friend's challenge shows a snackbar to accept it.
class LiveEventsListener extends ConsumerWidget {
  const LiveEventsListener({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(liveEventsProvider, (_, next) {
      final msg = next.value;
      if (msg == null) return;
      final router = ref.read(appRouterProvider);
      switch (msg['t']) {
        case 'gameStart':
          final route = Routes.liveGame(msg['gameId'] as String);
          final here = router.routerDelegate.currentConfiguration.uri.path;
          if (here == route) return;
          // From a game into its rematch, or from the challenge I just
          // accepted: replace that screen.
          if (here.startsWith('/play/live/') ||
              here.startsWith('/challenge/')) {
            unawaited(router.pushReplacement(route));
          } else {
            unawaited(router.push(route));
          }
        case 'challenge':
          final c = Challenge.fromJson(
            (msg['challenge'] as Map).cast<String, dynamic>(),
          );
          final l10n = AppLocalizations.of(context);
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              key: const Key('incoming-challenge'),
              duration: const Duration(seconds: 20),
              content: Text(l10n.incomingChallenge(c.challengerName, c.tc)),
              action: SnackBarAction(
                label: l10n.acceptChallenge,
                onPressed: () => router.push(Routes.challenge(c.id)),
              ),
            ),
          );
      }
    });
    return child;
  }
}
