import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'src/background/pluto_background.dart';
import 'src/nav_bar/nav_bar.dart';
import 'src/theme/pluto_ui.dart';
import 'user_profile_repository.dart';

class ItemShopPage extends StatefulWidget {
  const ItemShopPage({Key? key}) : super(key: key);

  @override
  State<ItemShopPage> createState() => _ItemShopPageState();
}

class _ItemShopPageState extends State<ItemShopPage> {
  final UserProfileRepository _profileRepository = UserProfileRepository();

  String? _redeemingRewardId;
  String? _ensureProfileUid;
  Future<void>? _ensureProfileFuture;

  String _fallbackDisplayNameForUser(User user) {
    final String userDisplayName = (user.displayName ?? '').trim();
    if (userDisplayName.isNotEmpty) {
      return userDisplayName;
    }

    final String email = (user.email ?? '').trim();
    if (!email.contains('@')) {
      return 'Pluto Member';
    }
    final String localPart = email.split('@').first.trim();
    if (localPart.isEmpty) {
      return 'Pluto Member';
    }
    return localPart;
  }

  Future<void> _ensureProfileExists(User user) {
    if (_ensureProfileUid == user.uid && _ensureProfileFuture != null) {
      return _ensureProfileFuture!;
    }

    _ensureProfileUid = user.uid;
    _ensureProfileFuture = _profileRepository.ensureProfileForUser(user);
    return _ensureProfileFuture!;
  }

  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Points are spent right away, so ask before the tap counts.
  Future<void> _confirmRedeem({
    required User user,
    required RewardItem rewardItem,
  }) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text('Redeem ${rewardItem.name}?'),
        content: Text(
            'This spends ${rewardItem.pointsCost} of your Pluto Points.'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Redeem'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _redeemReward(user: user, rewardItem: rewardItem);
  }

  Future<void> _redeemReward({
    required User user,
    required RewardItem rewardItem,
  }) async {
    if (_redeemingRewardId != null) {
      return;
    }

    setState(() {
      _redeemingRewardId = rewardItem.id;
    });

    try {
      final Map<String, dynamic> receipt =
          await _profileRepository.redeemReward(
        uid: user.uid,
        rewardItem: rewardItem,
      );
      if (!mounted) {
        return;
      }
      _say('Reward request submitted: ${receipt['rewardName']} '
          '(${receipt['pointsCost']} Pluto Points).');
    } catch (error) {
      if (!mounted) {
        return;
      }
      _say('Redeem failed: '
          '${error is FirebaseException ? error.message ?? error.code : error}');
    } finally {
      if (mounted) {
        setState(() {
          _redeemingRewardId = null;
        });
      }
    }
  }

  void _showCannotAffordMessage({
    required RewardItem rewardItem,
    required int pointsBalance,
  }) {
    final int pointsNeeded = rewardItem.pointsCost - pointsBalance;
    final String message = pointsNeeded > 0
        ? 'Not enough Pluto Points for ${rewardItem.name}. You need $pointsNeeded more.'
        : 'Not enough Pluto Points for ${rewardItem.name}.';

    if (!mounted) {
      return;
    }

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Widget _buildSignedOutState() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Card(
          color: PlutoColors.surface,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Sign in to open the rewards shop',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Redeem your Pluto Points for tickets, merch, and experiences.',
                  style: TextStyle(color: Colors.white70),
                ),
                const SizedBox(height: 14),
                ElevatedButton(
                  onPressed: () => context.go('/sign-on'),
                  child: const Text('Sign in'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPointsSummaryCard(UserProfile profile) {
    return Card(
      color: const Color(0xFF332341),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Your rewards wallet',
              style: TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
                'Event check-ins and hidden QR codes turn into real perks.',
                style: TextStyle(color: PlutoColors.muted, height: 1.5)),
            const SizedBox(height: 16),
            PlutoStats(stats: <(String, String)>[
              ('Points to spend', '${profile.pointsBalance}'),
              ('Earned so far', '${profile.lifetimePoints}'),
              ('Tier', profile.tierName),
            ]),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: () => context.go('/scan-qr'),
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan a QR code'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShopCard({
    required User user,
    required UserProfile profile,
  }) {
    return Card(
      color: PlutoColors.surface,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: StreamBuilder<List<RewardItem>>(
          stream: _profileRepository.watchActiveRewardItems(),
          builder:
              (BuildContext context, AsyncSnapshot<List<RewardItem>> snapshot) {
            final List<RewardItem> rewards = snapshot.data ?? <RewardItem>[];

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Rewards shop',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Redeem Pluto Points for tickets, merch, or special experiences.',
                  style: TextStyle(color: Colors.white70),
                ),
                if (snapshot.connectionState == ConnectionState.waiting)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: CircularProgressIndicator(),
                  ),
                if (snapshot.hasError)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      'Unable to load rewards: ${snapshot.error}',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ),
                if (!snapshot.hasError &&
                    snapshot.connectionState != ConnectionState.waiting &&
                    rewards.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'Nothing in the shop right now. Check back before the next event.',
                      style: TextStyle(color: Colors.white70),
                    ),
                  ),
                ...rewards.map((RewardItem reward) {
                  final bool canAfford =
                      profile.pointsBalance >= reward.pointsCost;
                  final bool isRedeeming = _redeemingRewardId == reward.id;

                  final int needed = reward.pointsCost - profile.pointsBalance;
                  final int? left = reward.inventory;
                  return Padding(
                    padding: const EdgeInsets.only(top: 20),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: reward.imageBytes == null
                              ? const PlutoArtPlaceholder(width: 88, height: 88)
                              : Image.memory(
                                  reward.imageBytes!,
                                  width: 88,
                                  height: 88,
                                  fit: BoxFit.cover,
                                ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                reward.name,
                                style: const TextStyle(
                                  fontSize: 17,
                                  height: 1.25,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (reward.description.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    reward.description,
                                    style: const TextStyle(
                                      color: PlutoColors.muted,
                                      height: 1.45,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 8),
                              Text.rich(TextSpan(children: <InlineSpan>[
                                TextSpan(
                                  text:
                                      '${reward.pointsCost} ${reward.pointsCost == 1 ? 'point' : 'points'}',
                                  style: const TextStyle(
                                    color: PlutoColors.orange,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (left != null && left <= 20)
                                  TextSpan(
                                    text: left == 0
                                        ? '  Out of stock'
                                        : '  $left left',
                                    style: const TextStyle(
                                        color: PlutoColors.muted),
                                  ),
                              ])),
                              const SizedBox(height: 10),
                              if (canAfford)
                                ElevatedButton(
                                  onPressed: isRedeeming
                                      ? null
                                      : () => _confirmRedeem(
                                            user: user,
                                            rewardItem: reward,
                                          ),
                                  child: Text(isRedeeming
                                      ? 'Redeeming...'
                                      : 'Redeem'),
                                )
                              else
                                OutlinedButton(
                                  onPressed: () => _showCannotAffordMessage(
                                    rewardItem: reward,
                                    pointsBalance: profile.pointsBalance,
                                  ),
                                  child: Text(
                                      '$needed more ${needed == 1 ? 'point' : 'points'} needed'),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildShopContent({
    required User user,
    required UserProfile profile,
  }) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth < 1100) {
          return ListView(
            padding: EdgeInsets.fromLTRB(
                16, 16, 16, plutoScrollBottomInset(context)),
            children: <Widget>[
              _buildPointsSummaryCard(profile),
              const SizedBox(height: 14),
              _buildShopCard(user: user, profile: profile),
            ],
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                flex: 4,
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                      bottom: plutoScrollBottomInset(context)),
                  child: _buildPointsSummaryCard(profile),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 8,
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                      bottom: plutoScrollBottomInset(context)),
                  child: _buildShopCard(user: user, profile: profile),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStandaloneScaffold(Widget body) {
    return Scaffold(
      appBar: const NavBar(isDarkModeBtnVisible: true),
      body: Stack(
        children: <Widget>[
          const PlutoBackground(),
          body,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      initialData: FirebaseAuth.instance.currentUser,
      builder: (BuildContext context, AsyncSnapshot<User?> authSnapshot) {
        if (authSnapshot.connectionState == ConnectionState.waiting) {
          return _buildStandaloneScaffold(
            const Center(child: CircularProgressIndicator()),
          );
        }

        final User? user = authSnapshot.data;
        if (user == null) {
          return _buildStandaloneScaffold(_buildSignedOutState());
        }

        return FutureBuilder<void>(
          future: _ensureProfileExists(user),
          builder: (BuildContext context, AsyncSnapshot<void> ensureSnapshot) {
            if (ensureSnapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            if (ensureSnapshot.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'Could not initialize profile: ${ensureSnapshot.error}',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              );
            }

            return StreamBuilder<UserProfile?>(
              stream: _profileRepository.watchProfile(
                uid: user.uid,
                fallbackDisplayName: _fallbackDisplayNameForUser(user),
              ),
              builder: (BuildContext context,
                  AsyncSnapshot<UserProfile?> profileSnapshot) {
                if (profileSnapshot.connectionState ==
                    ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (profileSnapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        'Could not load profile: ${profileSnapshot.error}',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  );
                }

                final UserProfile? profile = profileSnapshot.data;
                if (profile == null) {
                  return const Center(child: CircularProgressIndicator());
                }

                return Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: _buildShopContent(user: user, profile: profile),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}
