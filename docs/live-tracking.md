# Friend map live tracking

When a live-tracking URL is configured, opening the app requests a short-lived
live tracking session for all devices in the account's device list, including the
viewer's own phone if present. Those phones can enter live tracking even when
their own maps are closed. The app renews that session every 15 seconds while the
app is resumed, across all tabs. These renewals maintain the viewing session;
positions arrive through `/api/socket`, with no separate 15-second position polling
or 30-second local location timer. Backgrounding the app releases
the session. A disconnected viewer's session expires after 30 seconds. Phones
restore normal tracking once all viewers' sessions end, as detected by the native
lease check or expiry. Without a live-tracking URL, app visibility does not change
the normal tracking profile.

The Docker sidecar authenticates each viewer against Traccar and verifies access
to every requested device. Multiple viewers share a device session: one viewer
leaving does not stop another viewer's session. A push starts a session; devices
then check the sidecar every 10 seconds to obtain renewals or cancellation. There
is no push per location update or per viewer renewal. The native temporary profile
requests high accuracy, a five-second interval, and no stationary stop detection.
The normal profile restores medium accuracy, 600 seconds, and the SDK's normal stop
detection. Android uses zero distance so SDK 1.0.11 retains the provider interval.
iOS uses a 75-meter movement threshold in baseline mode (plus 600 seconds and stop
detection) so moving phones upload continuously while stationary phones sleep, and
uses `Int32.max` distance in live mode so only the five-second time trigger fires.
First fixes and stationary transitions can upload immediately. Neither OS guarantees
an exact five-second cadence.

Positions are collected and uploaded through Traccar Client SDK 1.0.11. Map marker
updates continue through the existing Traccar `/api/socket` connection. The sidecar
does not receive or store coordinates.

The avatar dot on the map and People list is green only for a valid GPS fix less
than 15 seconds old, using its `fixTime`. It turns gray automatically when that fix
expires, even if no more updates arrive. Missing timestamps and future-dated fixes
are gray. Traccar's device connection status does not control the dot.

## Notification and position flow

```mermaid
sequenceDiagram
    participant Viewer as Viewer app
    participant Sidecar as Sidecar container
    participant Push as FCM / APNs
    participant Phone as Friend phone
    participant Traccar as Traccar server
    Viewer->>Sidecar: Create 30-second view lease
    Sidecar->>Traccar: Validate session and device access
    Sidecar->>Push: Coalesced activation request + expiry
    Push->>Phone: Data / location push
    Phone->>Sidecar: Read authorized device lease
    Sidecar-->>Phone: Expiry and server time
    Phone->>Phone: Apply temporary SDK profile
    loop While the app remains open
        Phone->>Traccar: SDK position uploads
        Traccar-->>Viewer: WebSocket position updates
        Viewer->>Sidecar: Renew viewing lease every 15 seconds
        Phone->>Sidecar: Recheck lease every 10 seconds
    end
    Viewer->>Sidecar: Release lease when the app is backgrounded
    Phone->>Phone: Restore normal profile after cancellation / expiry
```

FCM and APNs carry an activation request and expiry, not coordinates. Position data
travels directly from the phone's Traccar SDK to Traccar. A second viewer keeps the
same device lease active; backgrounding one viewer does not cancel another viewer's session.

## Components

- `lib/services/tracking/live_tracking_service.dart`: registration and viewer leases.
- `lib/app_state.dart` and `lib/screens/home_screen.dart`: foreground visibility,
  app lifecycle, authenticated session, device list, and reset.
- `android/.../live/`: native FCM handler and temporary SDK configuration controller.
- `ios/LiveTrackingSDK`: local native SDK adapter used by Runner and its extension.
  This adds integration around upstream Traccar's binary SDK; it does not change the
  upstream Kotlin sources or require a separately rebuilt Traccar framework. The
  Flutter dependency is pinned to match the adapter's native SDK version.
- `ios/LocationPushService`: APNs location push extension.
- `sidecar/`: HTTP service, SQLite token registry, APNs/FCM senders, Docker configuration.

The feature is opt-in at login. Enter an HTTPS live-tracking URL in the manual
connection form or include it in the provisioning QR code. Leaving it blank
continues ordinary tracking without registration or viewing sessions. The URL is
saved with the connection settings; no compile-time flag is needed.

## Deploy alongside Traccar

Use Node 24 or later for local development. The container includes Node 24.

1. Attach Traccar and the sidecar to the same Docker network. The supplied Compose
   file expects an existing external network named `traccar`. Set `networks.traccar.name`
   in `sidecar/compose.yaml` to your actual network name. Traccar must be resolvable as `traccar`, or change
   `TRACCAR_MANAGER_URL` to its service name and manager port.
2. Edit the inline `environment` options in `sidecar/compose.yaml` and create
   `sidecar/secrets/`. No `.env` file is needed.
3. Mount a Firebase service-account JSON file as `firebase-service-account.json` and
   your APNs key as `AuthKey.p8`. Fill in the Apple key ID, team ID, and bundle ID.
   Set `APNS_SANDBOX=true` for development provisioning, `false` for TestFlight/store.
   The supplied service sends Android **high-priority data messages**. No Firebase
   or Apple credentials belong in the mobile application or Git.
4. Run:

   ```sh
   cd sidecar
   docker compose pull
   docker compose up -d
   ```

5. Expose the service through an HTTPS reverse proxy. The host binding is
   `127.0.0.1:8081`, so a host proxy can reach it. A proxy in Docker can instead join
   the same network and use `http://live-tracking:8080`. Forward `/v1/*` unchanged.
   Do not log `X-Traccar-Session` or `Authorization` headers. Internal Traccar traffic
   may use HTTP on the private Docker network; mobile-to-sidecar traffic must use
   HTTPS. This service is tied to one configured Traccar instance.
6. Set the public sidecar URL (for example `https://live.example.com`) in the
   app's **Live tracking URL (optional)** login field, or generate a base64 QR
   code with this UTF-8 payload:

   ```text
   v2;https://client.example.com;https://manager.example.com;https://live.example.com;manager@example.com;password
   ```

   Existing installations can reset their connection and log in again with the
   updated settings. Legacy four-field QR codes leave live tracking disabled.

Device ownership is recorded automatically during onboarding; there is no
`device-owners.json` file or per-user container configuration. The username entered
in the app is the SDK's Traccar `uniqueId`, separate from the shared manager login.

When an existing username is entered, the app shows a warning. Choosing **Use on
this phone** revokes the previous phone's live-tracking token immediately, even
before a new push token is available. The existing Traccar device, history, picture,
and sharing are preserved; its display name is updated. Stop ordinary tracking on
the old phone to avoid two SDKs uploading locations under the same username. The
sidecar cannot remotely disable ordinary SDK uploads.

Each installation keeps a random credential in secure storage. Normal reconnects
and push-token refreshes must present that credential, so a replaced phone cannot
silently reclaim its registration or unregister the replacement. Explicit takeover
is permitted for any authenticated account with access to the device. The warning
is a confirmation, not proof of personal identity; shared manager credentials allow
users to deliberately take over any accessible username. First names can repeat;
only duplicate device usernames trigger takeover.

When a live-tracking URL is configured, onboarding must successfully claim the
device before completing. A sidecar outage during ordinary use still leaves normal
SDK tracking available. Installation credentials are retained across local setup
resets, scoped to the sidecar URL and username.

SQLite claims and registrations survive container restarts in the named volume.
Installation credentials and device API bearer tokens are stored only as hashes
on the server. Viewer leases are ephemeral; a sidecar restart ends them. Run one
sidecar instance: leases and push coalescing
are held in process memory. No changes to stock Traccar are required. Existing
SQLite databases gain the claims table automatically. Deploy the updated app with
the updated sidecar: older clients cannot register without an installation
credential. Existing registrations remain usable until a new installation claims
them. An old `DEVICE_OWNERS_FILE` setting or JSON file is no longer used.

## Container publishing

`.github/workflows/sidecar-image.yaml` tests and builds the sidecar when its files
change. Pushes to `main`, and manual workflow runs, publish
`ghcr.io/1upbyte/trakkar-sidecar:latest`, a branch tag, and a commit SHA tag.
Pull requests test and build without publishing. Images support Linux amd64 and arm64.
The most recent publication updates `latest`.

The workflow authenticates with GitHub's automatic `GITHUB_TOKEN` and requests
`packages: write`; no registry password or push-provider credentials are needed
for the build. The first image becomes available after the workflow runs on GitHub.
Compose pulls that image instead of building locally. To pin a deployment to a
particular revision, replace `latest` in `compose.yaml` with its `sha-<full-commit>` tag.

If the GHCR package is private, authenticate on the deployment host using a GitHub
personal access token with `read:packages` and `docker login ghcr.io`. Alternatively,
make the package public in its GitHub package settings to allow unauthenticated pulls.
Push-provider credentials remain mounted at runtime from
`sidecar/secrets/`; they are excluded from the Docker build context.

## Android setup and behavior

Add your Firebase Android app for `com.oneupbyte.trakkar` and place its
`google-services.json` in `android/app/`. The Google Services Gradle plugin is
applied only when that file exists. Without it, ordinary tracking still builds
but FCM registration is unavailable.

Android initializes and configures ordinary SDK tracking through the native
controller once. Unchanged profiles do not rebuild the SDK. Profile changes are
serialized and, when an enabled tracker requires a foreground service, wait for
that service to enter the foreground before rebuilding it. This prevents stopping
a service between Android's start request and its required foreground notification.
A startup timeout is reported as a tracking setup error rather than forcing a
rebuild while the service is still pending.

The native handler uses the SDK's existing configuration API. It only changes an
already enabled tracker, and does not launch a foreground service or permission
prompt from a push. The existing Traccar foreground location service carries the
ongoing tracking work.
While the Android app is visible, each successful viewer renewal also asks the
native controller to check this phone's authorized device session. This recovers
from a missed or delayed activation push without restarting stopped tracking.
The controller still reads the device-scoped lease; the viewer response cannot
activate a device directly.

Android treats the push as a wake-up hint and fetches the current authorized
session before changing the tracking profile. The payload's absolute expiry is
not compared with the phone's clock. The server-relative remaining lease is
clamped to 30 seconds and tracked with Android's monotonic elapsed clock, so clock
skew and wall-clock adjustments cannot reject valid sessions or prolong them.
Expired or released sessions cannot activate tracking, including delayed pushes.

A temporary-profile marker is persisted before switching. On process startup the
controller restores the baseline before checking the current server session. A
failed renewal cannot extend the old expiry. Stopped tracking is not restarted by
an incoming push. Reset clears the local native registration as well as deleting
its sidecar registration when reachable.

Android activation uses high-priority FCM data messages so FCM can wake a sleeping
phone. On activation the app posts a visible **Live location sharing** status on a
low-importance channel with no sound or vibration, and removes it when live mode
ends. On Android 8 and later the status also expires automatically unless renewed.
This user-visible indication supports FCM's high-priority delivery requirements;
it is not an invisible background push. Keep notifications enabled and the live
sharing channel unblocked. Notification settings, Doze, lost connectivity,
stopped/killed tracking services, revoked permissions, and battery restrictions
can still prevent immediate activation. High priority improves delivery urgency;
it does not guarantee delivery or restart tracking that someone stopped.
See [FCM priority rules](https://firebase.google.com/docs/cloud-messaging/android-message-priority)
and [Android foreground service restrictions](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start).

## iOS setup and behavior

Open `ios/Runner.xcworkspace`. The project contains Runner and an embedded
`LocationPushService` extension. Both link the local `TrakkarLiveTrackingSDK`
package, which reuses upstream Traccar SDK 1.0.11. All current iOS plugins use
Swift Package Manager; the obsolete CocoaPods integration was removed.

Configure the same signing team for both targets, enable the Location Push Service
Extension entitlement and APNs capability in your developer account/provisioning,
and provision the App Group `group.com.oneupbyte.trakkar.live` for both targets.
If you change the bundle ID, update both targets, the App Group entitlements and
`LiveTrackingState.group`, plus the sidecar's `APNS_BUNDLE_ID`. Debug uses the APNs
development entitlement; Release/Profile use production.

Always and Precise location access remain required. Registration uses the separate
location push token from `startMonitoringLocationPushes`, not the ordinary alert
notification token. The APNs sender uses the `<bundle-id>.location-query` topic.

The extension checks the server session, writes its expiry into protected App Group
storage, signals an already-running main process, and uses the SDK to request and
upload a fix. It starts Core Location live updates for the handoff. The native main
app restores its Core Location sessions at launch, reads the shared lease, and
switches the SDK into the temporary profile. Native timers/session polling handle
expiry without depending on Flutter's UI isolate.

On iOS 18 and later, the main app retains its Always authorization service session
while tracking is enabled, including between viewer leases, and recreates it
synchronously on background launch. The extension establishes its authorization
session before fetching the lease. Only the high-frequency background activity
session ends when the viewer lease ends; stopping tracking or resetting setup
also releases the authorization session.

While the iOS app is visible, successful viewer renewals also reconcile this
phone's authenticated device lease. This recovers a missed activation push,
including during the APNs kick cooldown, without restarting stopped tracking.
Reconciliation requests received during a lease check are coalesced and retried
after the current task ends. A conflicting registration or extension state write
also triggers reconciliation against the latest registration rather than dropping
the activation.

Explicit enable/disable updates read and write shared state under one cross-process
lock, so an extension lease write cannot invalidate a stop operation. A native
disable failure is reported to the app while ordinary SDK tracking is still stopped;
the app must not report successful shutdown while push reporting may remain enabled.

iOS treats the push as a wake-up hint and confirms the lease with the sidecar.
It does not compare the push's server timestamp with the phone's clock. The
remaining lease is calculated from the server's expiry and server time, capped
at 30 seconds, so an incorrectly set phone clock does not reject valid pushes.
The native deadline uses Mach continuous time, which includes device sleep and
is unaffected by wall-clock changes. A failed renewal cannot extend that deadline.
After a process launch, the app confirms the lease with the server again before
activating; a deadline persisted before a reboot cannot reactivate live tracking
while offline. Ordinary SDK tracking remains available during a sidecar outage.

**High-frequency background handoff requires iOS 18 or later in this implementation**
(`CLServiceSession` plus `CLBackgroundActivitySession`). On iOS 15–17 the extension
can request a single SDK fix but the temporary continuous profile is not activated.
The extension declares the location background mode required by the SDK's
`allowsBackgroundLocationUpdates` setting. It uses its own SDK configuration/database, seeded from shared connection
information, and keeps that instance's normal tracker stopped. It does not share
Traccar's main-app SQLite queue or write Flutter secure session credentials to the
App Group. The shared bearer token only permits reading this device's live lease.

Apple documents handing long-running/high-frequency reporting to the main app
rather than sending repeated location pushes. This handoff remains subject to Core
Location execution and device state, and must be tested on physical iPhones. It is
not a guarantee that every push immediately launches continuous tracking.
[Apple location push documentation](https://developer.apple.com/documentation/corelocation/creating-a-location-push-service-extension)

The sidecar enforces at least 30 seconds between successful iOS kicks (15 seconds
for Android) plus a rolling 300-pushes-per-24-hour cap per iOS device. Renewing an
active session does not need another push. This keeps repeated app opens responsive
while protecting Apple's approximately 360-events-per-day quota; it does not
represent an unlimited-live-tracking guarantee.

## Battery saver

Deploy the updated sidecar before updating the apps. It creates the
`battery_saver` table in the existing SQLite database at startup. There are
no new environment variables or push types. If a reverse proxy restricts
routes, allow `PUT /v1/battery-saver` and forward the Authorization header.

While tracking is enabled, registered phones report saver changes using
their device token. Android listens in the tracking process. Both the iOS
app and location push extension can report changes while running. The next
device session check repairs missed or failed reports. A suspended or
offline phone may therefore appear out of date until it runs and reconnects.
Stopping tracking stops reports. Removing or transferring the registration
clears the stored reading.

The initial view and each 15-second renewal return the latest readings for
the requested devices. No extra viewer connection or notification is needed.
`batterySavers` maps device IDs to `{enabled, observedAt}`, omitting unknown
values. The phone supplies `observedAt` in Unix milliseconds so older reports
cannot replace newer ones. A later iOS fix with an explicit `batterySaver`
value takes precedence. The sidecar never receives coordinates for this feature.

## HTTP contract

Viewer endpoints use `X-Traccar-Session: JSESSIONID=...`. The sidecar validates that
cookie with its configured Traccar manager; it does not accept a caller-supplied
manager URL or store the cookie persistently.

| Endpoint | Request | Response |
| --- | --- | --- |
| `POST /v1/devices` | `{uniqueId, platform, pushToken}`; owner only | `{deviceId, deviceToken}` |
| `DELETE /v1/devices` | `{deviceId}`; registered owner only | `{}` |
| `PUT /v1/views/<viewId>` | `{deviceIds:[...]}` for accessible devices | `{expiresAt,batterySavers}` |
| `DELETE /v1/views/<viewId>` | authenticated viewer | `{}` |
| `PUT /v1/battery-saver` | `Authorization: Bearer <deviceToken>` and `{enabled,observedAt}` | `{}` |
| `GET /v1/device-session` | `Authorization: Bearer <deviceToken>` | `{expiresAt,serverTime,batterySaver}` with an empty saver object until the first report |
| `GET /health` | none | `{ok:true}` |

`viewId` is per viewer instance; it is not a device ID. Push payloads contain
`type=live_tracking` and a string `expiresAt` in epoch milliseconds. There is a
100-device limit per viewing session and a per-user authenticated API rate limit.
API requests fail closed if Traccar is unavailable. Device renewals use scoped
opaque tokens and calculate remaining lease time against the server clock.

## Verification

To diagnose Android activation, enable sidecar diagnostics with
`docker run -e TRAKKAR_DEUG=1 ...`, or start Compose with
`TRAKKAR_DEUG=1 docker compose up -d live-tracking`. The variable name is
`TRAKKAR_DEUG`; only the exact value `1` enables diagnostics, and they are off by
default. Install an Android **debug** build (`flutter build apk --debug`);
release and profile builds omit these Android diagnostic logs. Watch the server with
`docker compose logs -f --timestamps live-tracking` and the connected phone with
`adb logcat -s TrakkarLive:I '*:S'`. Background all viewer apps for at least 35 seconds,
then open a viewer app whose account includes the tracked device. For an isolated background push test,
keep the tracked phone's app backgrounded and use a second phone as the viewer.

The sidecar logs `device_registered`, `push_attempt`, `push_accepted`,
`push_failed`, and `push_skipped` with a device ID and safe reason where relevant.
`push_accepted` means the provider accepted the request, not that Android received
it. `device_session_checked` records the phone reading its lease; the foreground
fallback can also cause this event, so it does not prove push delivery.
Android logs `push_received`, `activation_rejected` with a reason, and
`live_profile_activated`. Logs omit credentials, push tokens, and coordinates.
If activation succeeds but positions remain stale, inspect the SDK logs for
location collection and upload failures next.

Automated checks:

```sh
cd sidecar
npm test
cd ..
flutter test test/services/live_tracking_service_test.dart test/services/tracker_service_test.dart
python3 -m unittest discover -s test/native -p 'test_*.py' -v
flutter analyze lib/services/tracking lib/services/tracker_service.dart lib/app_state.dart lib/screens/home_screen.dart
flutter build apk --debug
flutter build ios --simulator --debug --no-codesign
```

Before calling the deployment live, test with two provisioned physical devices:

1. Keep the tracked phone's app in the background with tracking enabled. Open the
   viewer's app on any tab. Verify actual Traccar fix timestamps and WebSocket marker updates.
2. Keep the viewer app open longer than 30 seconds: verify the session extends without
   repeated pushes. Add another viewer, then background the first viewer's app.
3. Background the last viewer's app or disconnect it. Verify the normal profile returns
   within the lease lifetime plus an in-flight network request; no permanent live mode.
4. Stop/restart the tracked process during a session and verify baseline recovery.
5. Test Android Doze, iOS background handoff, lost connectivity, revoked location
   permission, and an unauthorized account attempting registration/viewing.
6. Reset the tracked app and verify its old device token no longer enables tracking.
7. On a second phone, enter the same username, cancel the warning, then repeat and
   confirm takeover. Verify the numeric Traccar device ID and history are retained,
   the old token is rejected, and reopening/resetting the old app cannot replace or
   unregister the new phone without an explicit takeover.

Build/test results do not establish APNs/FCM delivery or iOS handoff reliability.
Those require real signing, server credentials, and physical-device validation.

### Validation on main

- The 46-test Flutter regression suite passed, including live-session renewal,
  disabled configuration, and concurrent registration tests.
- An additional HomeScreen lifecycle test passed for inactive startup, tab changes,
  and disposal, bringing the total verified Flutter tests to 47.
- `flutter analyze --no-pub` completed with no issues.
- Android debug APK compilation passed after rebuilding stale QR scanner output.
- `flutter build ios --simulator --debug --no-codesign --no-pub` passed for Runner
  and its embedded location push extension using Swift Package Manager.
- Actual APNs/FCM delivery and background handoff remain physical-device checks;
  they require the deployed sidecar, provider credentials, and Apple provisioning.
