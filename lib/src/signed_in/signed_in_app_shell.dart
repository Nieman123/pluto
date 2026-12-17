import 'dart:ui' show ImageFilter;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../app_review_banner.dart';
import '../background/pluto_background.dart';
import '../festival/festival_session.dart';
import '../nav_bar/nav_bar.dart';
import '../theme/pluto_ui.dart';

enum SignedInAppTab {
  tickets(
    label: 'Tickets',
    route: '/tickets',
    icon: Icons.confirmation_number_outlined,
    selectedIcon: Icons.confirmation_number,
  ),
  dashboard(
    label: 'Home',
    route: '/',
    icon: Icons.home_outlined,
    selectedIcon: Icons.home_rounded,
  ),
  rewards(
    label: 'Rewards',
    route: '/shop',
    icon: Icons.card_giftcard_outlined,
    selectedIcon: Icons.card_giftcard,
  ),
  // Shown only when the person holds a ticket to, or follows, a live
  // festival. Its label and route come from [FestivalSession].
  festival(
    label: 'Fest',
    route: '/festival',
    // Same tent when selected: the filled glyph is a different shape and
    // read as the icon changing. The pill behind it shows the selection.
    icon: Icons.festival_outlined,
    selectedIcon: Icons.festival_outlined,
  ),
  profile(
    label: 'Profile',
    route: '/profile',
    icon: Icons.person_outline,
    selectedIcon: Icons.person,
  );

  const SignedInAppTab({
    required this.label,
    required this.route,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final String route;
  final IconData icon;
  final IconData selectedIcon;
}

class SignedInAppShell extends StatelessWidget {
  const SignedInAppShell({
    Key? key,
    required this.selectedTab,
    required this.child,
    this.maxContentWidth = 1200,
  }) : super(key: key);

  final SignedInAppTab selectedTab;
  final Widget child;
  final double maxContentWidth;

  @override
  Widget build(BuildContext context) {
    // The nav floats over the page: extendBody lets content scroll behind its
    // blur, and Scaffold adds the nav's height to MediaQuery padding.bottom so
    // pages can pad their scroll views with [plutoScrollBottomInset].
    return Scaffold(
      appBar: const NavBar(isDarkModeBtnVisible: true),
      extendBody: true,
      bottomNavigationBar: PlutoBottomNavigation(selectedTab: selectedTab),
      body: Stack(
        children: <Widget>[
          const PlutoBackground(),
          SafeArea(
            top: false,
            bottom: false,
            child: Column(
              children: <Widget>[
                AppReviewBanner(
                    key: ValueKey(FirebaseAuth.instance.currentUser?.uid)),
                Expanded(
                  // The nested Navigator's opaque routes must not suppress
                  // accessibility for the demo banner preceding this region.
                  child: Semantics(
                      container: true,
                      child: Center(
                        child: ConstrainedBox(
                          constraints:
                              BoxConstraints(maxWidth: maxContentWidth),
                          child: child,
                        ),
                      )),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class AuthAwareSignedInAppShell extends StatelessWidget {
  const AuthAwareSignedInAppShell({
    Key? key,
    required this.currentPath,
    required this.child,
  }) : super(key: key);

  final String currentPath;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      initialData: FirebaseAuth.instance.currentUser,
      builder: (BuildContext context, AsyncSnapshot<User?> snapshot) {
        final User? user = snapshot.data;
        if (user == null) {
          if (!['/tickets', '/delete-account', '/profile/edit']
              .contains(currentPath)) return child;
          return Scaffold(
            appBar: const NavBar(isDarkModeBtnVisible: true),
            body: Stack(children: <Widget>[
              const PlutoBackground(),
              Center(
                  child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: child,
              )),
            ]),
          );
        }

        final SignedInAppTab selectedTab =
            SignedInAppTabX.fromPath(currentPath);
        return SignedInAppShell(
          selectedTab: selectedTab,
          maxContentWidth: selectedTab.maxContentWidth,
          child: child,
        );
      },
    );
  }
}

extension SignedInAppTabX on SignedInAppTab {
  static SignedInAppTab fromPath(String path) {
    if (path.startsWith('/profile/') || path == '/delete-account')
      return SignedInAppTab.profile;
    if (path == '/festival' || path.startsWith('/festival/'))
      return SignedInAppTab.festival;
    return SignedInAppTab.values.firstWhere(
      (SignedInAppTab tab) => tab.route == path,
      orElse: () => SignedInAppTab.dashboard,
    );
  }

  double get maxContentWidth {
    switch (this) {
      case SignedInAppTab.festival:
        return 1080;
      case SignedInAppTab.dashboard:
      case SignedInAppTab.rewards:
      case SignedInAppTab.profile:
      case SignedInAppTab.tickets:
        return 1200;
    }
  }
}

class PlutoBottomNavigation extends StatelessWidget {
  const PlutoBottomNavigation({
    super.key,
    required this.selectedTab,
    this.festivals,
  });

  final SignedInAppTab selectedTab;

  /// Festival state to read; defaults to [FestivalSession.instance].
  final ValueListenable<FestivalSessionState>? festivals;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FestivalSessionState>(
      valueListenable: festivals ?? FestivalSession.instance,
      builder: (BuildContext context, FestivalSessionState state, _) {
        final List<FestivalEntry> pinned = state.navEntries;
        final List<SignedInAppTab> tabs = <SignedInAppTab>[
          SignedInAppTab.dashboard,
          SignedInAppTab.rewards,
          SignedInAppTab.tickets,
          if (pinned.isNotEmpty || selectedTab == SignedInAppTab.festival)
            SignedInAppTab.festival,
          SignedInAppTab.profile,
        ];
        final String festivalLabel =
            pinned.length == 1 ? pinned.single.festival.shortName : 'Fest';
        final String festivalRoute = pinned.length == 1
            ? '/festival/${pinned.single.festival.slug}'
            : '/festival';
        return _buildBar(
          context,
          tabs: tabs,
          labelFor: (SignedInAppTab tab) =>
              tab == SignedInAppTab.festival ? festivalLabel : tab.label,
          routeFor: (SignedInAppTab tab) =>
              tab == SignedInAppTab.festival ? festivalRoute : tab.route,
        );
      },
    );
  }

  Widget _buildBar(
    BuildContext context, {
    required List<SignedInAppTab> tabs,
    required String Function(SignedInAppTab) labelFor,
    required String Function(SignedInAppTab) routeFor,
  }) {
    const Color navTextColor = PlutoColors.lilac;
    final Color selectedColor = Colors.white.withValues(alpha: 0.96);
    final Color unselectedColor = Colors.white.withValues(alpha: 0.72);
    final int selectedIndex = tabs.indexOf(selectedTab);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        // heightFactor keeps the bar its own height inside
        // Scaffold.bottomNavigationBar instead of filling the screen.
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            // Frosted glass: content scrolls behind the nav and stays faintly
            // visible through a translucent plum tint.
            child: ClipRRect(
              borderRadius: BorderRadius.circular(26),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                color: const Color(0xFF21192C).withValues(alpha: 0.72),
                border: Border.all(color: const Color(0x44D4B2FF)),
              ),
              child: NavigationBarTheme(
                data: NavigationBarThemeData(
                  iconTheme: WidgetStateProperty.resolveWith<IconThemeData>(
                    (Set<WidgetState> states) {
                      final bool isSelected =
                          states.contains(WidgetState.selected);
                      return IconThemeData(
                        color: isSelected ? selectedColor : unselectedColor,
                        size: isSelected ? 27 : 25,
                      );
                    },
                  ),
                  labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
                    (Set<WidgetState> states) {
                      final bool isSelected =
                          states.contains(WidgetState.selected);
                      return TextStyle(
                        color: isSelected ? selectedColor : unselectedColor,
                        fontSize: 12,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w600,
                      );
                    },
                  ),
                ),
                child: NavigationBar(
                  selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
                  height: 72,
                  backgroundColor: Colors.transparent,
                  indicatorColor: navTextColor.withValues(alpha: 0.28),
                  labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
                  onDestinationSelected: (int index) {
                    final SignedInAppTab tab = tabs[index];
                    final String route = routeFor(tab);
                    final GoRouter router = GoRouter.of(context);
                    if (tab == selectedTab &&
                        router.routeInformationProvider.value.uri.path ==
                            route) {
                      return;
                    }
                    if (!kIsWeb) HapticFeedback.selectionClick();
                    router.go(route);
                  },
                  destinations: tabs
                      .map(
                        (SignedInAppTab tab) => NavigationDestination(
                          icon: Icon(tab.icon),
                          selectedIcon: AnimatedScale(
                            scale: tab == selectedTab ? 1.08 : 1,
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            child: Icon(tab.selectedIcon),
                          ),
                          label: labelFor(tab),
                        ),
                      )
                      .toList(),
                ),
              ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
