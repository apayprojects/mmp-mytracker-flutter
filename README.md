# MMP MyTracker for Flutter

The wrapper gates MyTracker startup on the MMP install decision. Android and
iOS apps connect directly to https://mmp.earnok.site; no app backend is needed.

## Install

```yaml
dependencies:
  mmp_mytracker:
    git:
      url: https://github.com/apayprojects/mmp-mytracker-flutter.git
      ref: main
```

Run `flutter pub add firebase_core firebase_app_check`.

## Configure

1. [Set up Firebase for Flutter](https://firebase.google.com/docs/flutter/setup).
2. [Activate Firebase App Check](https://firebase.google.com/docs/app-check/flutter/default-providers)
   using Play Integrity on Android and App Attest on iOS.
3. Enter the Firebase App IDs from Firebase Project settings in the MMP app
   configuration and copy the MMP app ID.
4. Initialize Firebase and activate App Check before invoking the wrapper.

```dart
import 'package:firebase_app_check/firebase_app_check.dart';
import 'package:mmp_mytracker/mmp_mytracker.dart';

final tracker = MmpMyTracker.direct(
  sdkKey: const String.fromEnvironment('MYTRACKER_SDK_KEY'),
  appId: const String.fromEnvironment('MMP_APP_ID'),
  appCheckToken: () => FirebaseAppCheck.instance.getToken(),
);

Future<bool> initializeTracking(String? rawInstallReferrer) =>
    tracker.initialize(installReferrerString: rawInstallReferrer);
```

Set the two Dart build defines and reuse one wrapper instance per process.
Pass the complete raw install referrer when available. The wrapper exchanges
the App Check token for a short-lived token scoped to the app and install.
Only an allowed GET triggers SDK startup. POST reports the actual outcome
or a skipped initialization, and the final result is cached locally.
Transient request failures throw and can be retried with the same install ID.
A cached denial skips SDK startup on future launches. If POST denies after GET
allowed startup, the SDK has already started in that process.

Exclude `mmp_mytracker_install_<app-id>.json` and its `.tmp` file from app
backups to prevent a restored decision after reinstall. Direct mode uses a
separate cache from the older backend-based constructor.

See the [Flutter integration guide](https://mmp.earnok.site/docs/flutter).
