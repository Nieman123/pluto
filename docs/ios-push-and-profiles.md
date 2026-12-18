# iOS push setup and provisioning profile rotation

This covers two related jobs:

1. **Turning on iOS push** (Apple capability, APNs key, Firebase upload).
2. **Rotating provisioning profiles** after any capability change or yearly
   expiry, and putting the new profile into GitHub.

Do the Apple and Firebase steps once. Repeat the profile steps every time a
capability changes on an App ID or a profile is close to expiring. You do not
need a Mac for any of this.

| Environment | GitHub environment | Bundle ID | Firebase project |
| --- | --- | --- | --- |
| production | `production` | `events.pluto.app` | `pluto-9b6ca` |
| staging | `staging` | `events.pluto.app.staging` | `pluto-staging-92eb7` |

## Important: the app code is not wired for iOS push yet

The Apple and Firebase steps below are safe to do now, but iOS devices will not
receive pushes until a separate code change lands:

- `lib/push_notifications.dart` deliberately returns "unsupported" on iOS
  (`_iosNotificationsDisabled`).
- `ios/Runner/Runner.entitlements` has no `aps-environment` entitlement, and
  `ios/Runner/Info.plist` has no `remote-notification` background mode.
- `scripts/ios/release-signing.py` does not yet check the profile or archive
  for push.

Once the profiles below include Push Notifications, that code change can add
the entitlement, remove the iOS guard and extend the signing checks. Until
then, a profile with push enabled still signs today's app normally (a profile
may grant more than the app uses).

## 1. Enable Push Notifications on both App IDs

[Apple Developer](https://developer.apple.com/account) →
**Certificates, Identifiers & Profiles → Identifiers**.

For `events.pluto.app` and then `events.pluto.app.staging`:

1. Open the App ID.
2. Tick **Push Notifications**. Leave the existing capabilities on
   (Sign in with Apple, Associated Domains, App Attest). The release script
   rejects profiles that are missing any of them.
3. Save. Apple marks every existing profile for that App ID as **Invalid**;
   that is expected and fixed in step 4.

Ignore the "Configure" button for push certificates. We use a token (.p8) key
instead, which never expires and covers both apps.

## 2. Create an APNs key (.p8)

**Certificates, Identifiers & Profiles → Keys → +**:

1. Name it something like `Pluto APNs`.
2. Tick **Apple Push Notifications service (APNs)**. If Apple asks for an
   environment, choose **Sandbox & Production**; if it asks for a scope, choose
   **Team scoped** so one key works for both bundle IDs.
3. Continue, register, then **download** `AuthKey_<KEY_ID>.p8`. Apple lets you
   download it only once.
4. Note the **Key ID** (shown on the key page) and the **Team ID**
   (Membership details, top right of the account page).

This is a different key from the App Store Connect API key used by the
TestFlight workflow (`ASC_PRIVATE_KEY_P8`) and from any Sign in with Apple key.
Store it with the other iOS credentials in `ios-credentials/` (gitignored, as
is `AuthKey_*.p8`) and in your secure backup. It does not go into GitHub.

## 3. Upload the key to Firebase (both projects)

In the [Firebase console](https://console.firebase.google.com), for
**pluto-staging-92eb7** and then **pluto-9b6ca**:

1. **Project settings → Cloud Messaging**.
2. Under **Apple app configuration**, pick the iOS app
   (`events.pluto.app.staging` in staging, `events.pluto.app` in production).
3. **APNs Authentication Key → Upload**, choose the `.p8`, enter the Key ID and
   Team ID.

The same key file is uploaded to both projects.

## 4. Regenerate the provisioning profiles

**Certificates, Identifiers & Profiles → Profiles**. For each App Store
profile (`Pluto Events Production App Store`, and the staging one):

1. Open it, choose **Edit**, confirm the Apple Distribution certificate is
   still selected, and **Save/Generate**. (Or create a fresh
   **Distribution → App Store Connect** profile for the exact bundle ID, as in
   `docs/ios-testflight.md` step 3.)
2. Confirm the profile page lists **Push Notifications** among its enabled
   capabilities.
3. Download and save over the old files:
   - `ios-credentials\production.mobileprovision`
   - `ios-credentials\staging.mobileprovision`

App Store profiles expire after a year. The workflow fails with "Provisioning
profile is expired" when that happens; repeat this step and step 5.

## 5. Update `IOS_PROVISIONING_PROFILE_BASE64` in GitHub

Each GitHub environment has its own copy of this secret. Only the profile
changes; the distribution P12, its password and the App Store Connect API key
stay as they are.

### Option A: one command per environment (PowerShell)

Needs the GitHub CLI (`gh`) installed and signed in (`gh auth login`). Run it
from the repository folder, **`D:\git\pluto`**, so the relative
`ios-credentials\...` paths resolve. (`--repo` means the command itself works
from any folder, but then pass the full path to the file.)

```powershell
cd D:\git\pluto

[Convert]::ToBase64String([IO.File]::ReadAllBytes("$PWD\ios-credentials\staging.mobileprovision")) |
  gh secret set IOS_PROVISIONING_PROFILE_BASE64 --env staging --repo Nieman123/pluto

[Convert]::ToBase64String([IO.File]::ReadAllBytes("$PWD\ios-credentials\production.mobileprovision")) |
  gh secret set IOS_PROVISIONING_PROFILE_BASE64 --env production --repo Nieman123/pluto
```

Use `"$PWD\..."` (or a full path) rather than a bare relative path:
`ReadAllBytes` resolves relative paths against the .NET working folder, which
is not always the folder PowerShell shows.

Environment names are exactly `staging` and `production` (lowercase), as used by
`.github/workflows/ios-release.yml`.

### Option B: the helper script plus the GitHub website

```powershell
cd D:\git\pluto
python scripts/ios/create-signing-files.py encode --file=ios-credentials/staging.mobileprovision
python scripts/ios/create-signing-files.py encode --file=ios-credentials/production.mobileprovision
```

Then in **Settings → Environments → staging** (and **production**) →
**Environment secrets**, edit `IOS_PROVISIONING_PROFILE_BASE64` and paste the
contents of the matching `*.mobileprovision.base64.txt` file. Delete the
`.base64.txt` files afterwards.

## 6. Check it

Run **Actions → iOS TestFlight** with operation `build-only` for `staging`
(and then `production`) on a merged main SHA. The job validates the profile
(team, bundle ID, App Store type, expiry and required capabilities) before
building, so a wrong or stale profile fails early with a clear message.

## Primary references

- [Create a private key (Apple)](https://developer.apple.com/help/account/keys/create-a-private-key)
- [New features for APNs token authentication (Apple)](https://developer.apple.com/news/?id=wy4tb0uo)
- [Set up a Firebase Cloud Messaging client app on Apple platforms](https://firebase.google.com/docs/cloud-messaging/ios/client)
- [gh secret set](https://cli.github.com/manual/gh_secret_set)
