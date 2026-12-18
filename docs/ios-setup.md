# Pluto Events iOS foundation

The iOS project supports iPhone and iPad on iOS 15.5 or newer. QR scanning uses
Apple Vision on iOS and supports Apple Silicon simulators. It shares the member
UI, rewards, scavenger-hunt scanning, secure ticket wallet, browser checkout,
reviewer demo mode and profile with Android. Event administration stays on the
website. This foundation is ready for native compilation checks; it is not yet
a signed TestFlight or App Store release until distribution credentials are configured.
The manual **iOS TestFlight** workflow now builds and uploads signed device archives;
follow [the Windows-compatible setup guide](ios-testflight.md).

| Flavor | Bundle ID | Firebase project | Website |
| --- | --- | --- | --- |
| staging | `events.pluto.app.staging` | `pluto-staging-92eb7` | `https://pluto-staging-92eb7.web.app` |
| production | `events.pluto.app` | `pluto-9b6ca` | `https://pluto.events` |

## Implemented

- Native Flutter runner with scene lifecycle support and separate shared Xcode
  schemes/build configurations for both environments.
- Registered Firebase iOS apps and their environment-specific Google OAuth
  clients. The public SDK plists are in `ios/Firebase/<flavor>` and Dart build
  settings in `config/ios/<flavor>.json`. No Android or web Firebase app IDs are
  reused. `scripts/ios/prepare-config.py` rejects crossed environments and stages
  only the matching plist into the app bundle.
- Google iOS client initialization and callback URL scheme; the Web OAuth client
  remains the server client. Sign in with Apple is available on the native iOS
  sign-in and signup screens via Firebase's native nonce-protected provider.
  The Flutter web sign-in and signup screens also offer Apple sign-in through
  Firebase's popup flow. Native Android keeps it hidden. Apple sign-in requires
  the Apple/Firebase setup below before it can work.
- Camera/photo purpose strings, Keychain access for persistent tickets, branded
  opaque app icons and launch artwork using the approved Pluto icon.
- App privacy manifest describing account/profile/ticket data and required
  UserDefaults access. It is a starting declaration that must be checked against
  the final archive's aggregated SDK privacy report before submission. Native
  iOS analytics and notification prompts are disabled until their consent/delivery
  implementations are ready. There is no location permission or tracking prompt.
- Universal Link entitlement for each environment's host and the public
  `/.well-known/apple-app-site-association` endpoint. The confirmed Apple App ID
  prefix `W9Z7U26894` is configured for both environments in
  `functions/src/ios-links-config.json`; the matching backend release publishes
  these associations. Routes are restricted to `/app`, `/app/`,
  `/app/tickets`, and `/app/profile`; capability query/fragment values are
  preserved by the shared native router.
- `iOS validation` workflow: macOS simulator compilation of the staging flavor
  on pushes to `main` that touch app code. It no longer runs on pull requests
  (macOS minutes cost 10x on a private repo). For a branch or production check,
  run it from Actions > iOS validation > Run workflow and pick the branch and
  flavor (staging, production or both).
  These simulator artifacts cannot be installed on an iPhone or uploaded to
  App Store Connect and contain no signing credentials.

## Build on a Mac

Use Flutter 3.47.8 with Dart 3.13.7, Xcode and CocoaPods. The app uses the
FlutterFire 4.20.1 plugin versions. Verify that the generated `ios/Podfile.lock`
resolves `FirebaseFirestore` to `12.19.3` for the eMudhra security patch.
Firebase Analytics allows its own `12.19.x` pod in this backport. Run from the
repository root:

```sh
flutter pub get --enforce-lockfile
python3 -m unittest discover -s scripts/ios -p 'test_*.py'
flutter build ios --simulator --debug --flavor staging --dart-define-from-file=config/ios/staging.json
flutter run --flavor staging --dart-define-from-file=config/ios/staging.json
```

Replace `staging` with `production` in both places for that environment. Never
point a staging bundle at production. Run through Flutter so generated Dart
defines are available to the native configuration check. Open
`ios/Runner.xcworkspace` rather than the bare project when inspecting in Xcode.
Windows cannot compile, sign or run an iOS simulator; GitHub's macOS runners
provide the initial compilation check.

## Once the Apple membership is active

1. Enroll **Pluto Events LLC** as an organization if that is the desired App Store
   seller identity. Membership/account recovery is handled directly with Apple.
2. Share the public **Team ID**, then confirm the **App ID prefix** in Apple's
   identifiers page. They normally match for new accounts, but use the actual
   prefix for website associations. Configure the real team for Runner's signing;
   do not enter a placeholder team in source.
3. Register both explicit bundle IDs from the table. Enable **Sign in with Apple**
   and **Associated Domains** on each App ID. Do not enable push capabilities yet.
4. Enable the Apple provider in each corresponding Firebase Authentication
   project and configure any Apple keys/service IDs that Firebase requires.
   Use separate identifiers for staging and production. Keep Apple private keys,
   distribution certificates and provisioning profiles out of Git and chat.
   Configure Apple's private-email relay for the actual verification/receipt
   sender domains so Hide My Email users can receive Pluto messages.
5. The confirmed App ID prefix is already in `functions/src/ios-links-config.json`
   for each environment; deploy the matching backend. Confirm the association
   response is JSON over HTTPS without authentication or redirects. Rehearse
   cold/warm Universal Links on a physical iPhone; Safari may retain navigation
   in-browser for same-domain taps rather than opening the installed app.
6. Create App Store Connect records matching the existing bundle IDs. Separate
   staging and production records mirror the Android isolation; production
   TestFlight builds use the production backend. Confirm Apple's current
   upload SDK/Xcode requirements before creating a distributable archive.
7. Provision distribution signing and an App Store Connect API key using
   [the TestFlight setup guide](ios-testflight.md). The workflow requires a
   main-only revision, successful staging evidence for uploads, protected
   production approval and credentials in the selected GitHub environment.
   Temporary runner keychains and signing files are removed after each run.
   Do not add credentials to public Firebase/build config files.

## Before App Store submission

The iOS launch screen uses the transparent Pluto logo on a dark background in
both flavors. The home-screen/App Store icon keeps the purple gradient artwork.
To regenerate launch image densities after changing the logo, run
`python scripts/ios/generate-launch-logo.py` with Pillow installed.

- Rehearse the authenticated account deletion flow in the app and website.
  Apple-linked users must reauthenticate and revoke Apple access. Confirm native
  authorization-code revocation on a signed device after the provider is enabled.
  See `docs/account-deletion.md` for cleanup, retention and operational checks.
- Verify Apple sign-in, Google sign-in, email verification, Hide My Email receipt
  delivery, account linking and deletion on a signed physical-device build.
- Rehearse ticket claiming and QR display, offline wallet persistence after
  restart, scavenger-hunt rewards, profile image selection and payment handoff.
- Provide the existing isolated reviewer account via App Store Connect's review
  details; verify demo mode in the exact submitted iOS build. Keep its password
  out of repository documentation. See `docs/google-play-review-account.md` for
  the shared account enrollment and isolation design.
- Complete App Privacy disclosures using the final app/SDK behavior, and supply
  iPhone/iPad screenshots, support URL, privacy URL and review notes explaining
  that Stripe purchases are for attendance at physical events.
- Native push delivery, APNs credentials and Apple Wallet remain separate
  features. The current app does not promise those features in its store listing.
  Apple/Firebase setup for push and profile rotation is in
  `docs/ios-push-and-profiles.md`; the app code still disables push on iOS.

## Primary references

- [Flutter iOS flavors](https://docs.flutter.dev/deployment/flavors-ios)
- [Flutter iOS deployment](https://docs.flutter.dev/deployment/ios)
- [Google sign-in iOS configuration](https://pub.dev/packages/google_sign_in_ios)
- [Firebase Apple provider](https://firebase.google.com/docs/auth/flutter/federated-auth)
- [Apple account deletion](https://developer.apple.com/help/app-review/guideline-reference/5-1-1-account-deletion)
- [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
