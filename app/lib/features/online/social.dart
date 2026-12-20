import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/api/api_client.dart';
import '../../core/theme/tokens.dart';
import '../../l10n/app_localizations.dart';
import '../account/account.dart';
import '../account/error_text.dart';
import 'live_client.dart';

/// Web address the challenge links point at.
const kWebAppUrl = String.fromEnvironment(
  'EVILCHESS_WEB_URL',
  defaultValue: 'https://evilchess.app',
);

String challengeLink(String id) => '$kWebAppUrl/#/challenge/$id';

/// The challenge id in a pasted link (or a bare id).
String? challengeIdFrom(String input) {
  final t = input.trim();
  final m = RegExp(r'challenge/([A-Za-z0-9_-]+)').firstMatch(t);
  if (m != null) return m.group(1);
  return RegExp(r'^[A-Za-z0-9_-]{6,}$').hasMatch(t) ? t : null;
}

/// The time controls offered for quick pairing (same as the server's pools).
const kTimeControls = [
  '1+0',
  '2+1',
  '3+0',
  '3+2',
  '5+0',
  '5+3',
  '10+0',
  '10+5',
  '15+10',
  '30+0',
  '30+20',
];

/// Rating pool for a time control, as the server works it out.
String perfOf(String tc) {
  final parts = tc.split('+');
  final base = (double.tryParse(parts.first) ?? 0) * 60;
  final inc = int.tryParse(parts.last) ?? 0;
  final total = base + 40 * inc;
  return total < 180
      ? 'bullet'
      : total < 480
      ? 'blitz'
      : total < 1500
      ? 'rapid'
      : 'classical';
}

@immutable
class PerfRating {
  const PerfRating(this.rating, this.provisional, this.games);
  final int rating;
  final bool provisional;
  final int games;
  String get label => '$rating${provisional ? '?' : ''}';
}

Map<String, PerfRating> parseRatings(Object? json) => {
  for (final e in ((json as Map?) ?? const {}).entries)
    e.key as String: PerfRating(
      ((e.value as Map)['rating'] as num).toInt(),
      (e.value as Map)['provisional'] as bool? ?? false,
      ((e.value as Map)['games'] as num?)?.toInt() ?? 0,
    ),
};

/// My rating per pool (`bullet`, `blitz`, …).
final myRatingsProvider = FutureProvider.autoDispose<Map<String, PerfRating>>((
  ref,
) async {
  if (ref.watch(myUserIdProvider) == null) return const {};
  return parseRatings(
    await ref.watch(apiClientProvider).get('/api/v1/me/ratings'),
  );
});

@immutable
class Friend {
  const Friend({
    required this.id,
    required this.name,
    required this.online,
    this.playing,
  });

  final String id;
  final String name;
  final bool online;

  /// Game id when they are playing right now.
  final String? playing;
}

final friendsProvider = FutureProvider.autoDispose<List<Friend>>((ref) async {
  if (ref.watch(myUserIdProvider) == null) return const [];
  final list =
      await ref.watch(apiClientProvider).get('/api/v1/friends') as List;
  return [
    for (final f in list.cast<Map<String, dynamic>>())
      Friend(
        id: f['id'] as String,
        name: f['displayName'] as String,
        online: f['online'] as bool? ?? false,
        playing: f['playing'] as String?,
      ),
  ];
});

/// Games being played now, best first (each without its moves).
final liveGamesProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
      final list =
          await ref.watch(apiClientProvider).get('/api/v1/live/games') as List;
      return list.cast<Map<String, dynamic>>();
    });

@immutable
class Challenge {
  const Challenge({
    required this.id,
    required this.challengerId,
    required this.challengerName,
    required this.tc,
    required this.rated,
    required this.color,
    required this.status,
    this.gameId,
  });

  factory Challenge.fromJson(Map<String, dynamic> j) {
    final from = (j['challenger'] as Map).cast<String, dynamic>();
    return Challenge(
      id: j['id'] as String,
      challengerId: from['id'] as String,
      challengerName: from['name'] as String,
      tc: j['tc'] as String,
      rated: j['rated'] as bool? ?? false,
      color: j['color'] as String? ?? 'random',
      status: j['status'] as String? ?? 'open',
      gameId: j['gameId'] as String?,
    );
  }

  final String id;
  final String challengerId;
  final String challengerName;
  final String tc;
  final bool rated;
  final String color;
  final String status;
  final String? gameId;

  bool get open => status == 'open';
}

Future<Challenge> createChallenge(
  ApiClient api, {
  required String tc,
  required bool rated,
  String color = 'random',
  String? toUserId,
}) async {
  final json = await api.post('/api/v1/challenges', {
    'tc': tc,
    'rated': rated,
    'color': color,
    'toUserId': ?toUserId,
  });
  return Challenge.fromJson((json as Map).cast());
}

/// Accepts a challenge; returns the new game's id.
Future<String> acceptChallenge(ApiClient api, String id) async {
  final json = await api.post('/api/v1/challenges/$id/accept');
  return (json as Map)['gameId'] as String;
}

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<void> addFriend(BuildContext context, WidgetRef ref, String id) async {
  final l10n = AppLocalizations.of(context);
  try {
    await ref.read(apiClientProvider).post('/api/v1/friends/$id');
    ref.invalidate(friendsProvider);
    if (context.mounted) _toast(context, l10n.friendAdded);
  } on ApiException catch (e) {
    if (context.mounted) _toast(context, friendlyError(l10n, e));
  }
}

Future<void> removeFriend(WidgetRef ref, String id) async {
  await ref.read(apiClientProvider).delete('/api/v1/friends/$id');
  ref.invalidate(friendsProvider);
}

/// Asks why, then reports [userId] to the moderators.
Future<void> showReportSheet(
  BuildContext context,
  WidgetRef ref, {
  required String userId,
  required String name,
  String? gameId,
}) async {
  final l10n = AppLocalizations.of(context);
  final note = TextEditingController();
  var reason = 'cheat';
  final send = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (c) => StatefulBuilder(
      builder: (c, setState) => Padding(
        padding: EdgeInsets.fromLTRB(
          EcSpace.lg,
          0,
          EcSpace.lg,
          EcSpace.lg + MediaQuery.viewInsetsOf(c).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.reportPlayer(name),
              style: Theme.of(c).textTheme.titleLarge,
            ),
            const SizedBox(height: EcSpace.sm),
            RadioGroup<String>(
              groupValue: reason,
              onChanged: (v) => setState(() => reason = v ?? reason),
              child: Column(
                children: [
                  for (final (value, label) in [
                    ('cheat', l10n.reportCheat),
                    ('abuse', l10n.reportAbuse),
                    ('stalling', l10n.reportStalling),
                    ('boost', l10n.reportBoost),
                    ('other', l10n.reportOther),
                  ])
                    RadioListTile<String>(
                      key: Key('reason-$value'),
                      contentPadding: EdgeInsets.zero,
                      value: value,
                      title: Text(label),
                    ),
                ],
              ),
            ),
            TextField(
              controller: note,
              maxLength: 500,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(hintText: l10n.reportNoteHint),
            ),
            const SizedBox(height: EcSpace.sm),
            FilledButton(
              key: const Key('send-report'),
              onPressed: () => Navigator.pop(c, true),
              child: Text(l10n.reportSend),
            ),
          ],
        ),
      ),
    ),
  );
  final text = note.text.trim();
  note.dispose();
  if (send != true) return;
  try {
    await ref.read(apiClientProvider).post('/api/v1/reports', {
      'userId': userId,
      'gameId': ?gameId,
      'reason': reason,
      if (text.isNotEmpty) 'note': text,
    });
    if (context.mounted) _toast(context, l10n.reportSent);
  } on ApiException catch (e) {
    if (context.mounted) _toast(context, friendlyError(l10n, e));
  }
}
