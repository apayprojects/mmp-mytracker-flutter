# MMP MyTracker for Flutter

The wrapper checks if your Android or iOS app may initialize MyTracker.
It calls https://mmp.earnok.site directly with your app's MMP API key. No
Firebase project or integrator backend is required.

## Install

```yaml
dependencies:
  mmp_mytracker:
    git:
      url: https://github.com/apayprojects/mmp-mytracker-flutter.git
      ref: main
```

Run `flutter pub get` and issue an API key for your app in the MMP dashboard.
Use your separate MyTracker SDK key for SDK initialization.

```dart
import 'package:mmp_mytracker/mmp_mytracker.dart';

final tracker = MmpMyTracker.direct(
  sdkKey: const String.fromEnvironment('MYTRACKER_SDK_KEY'),
  apiKey: const String.fromEnvironment('MMP_API_KEY'),
);

Future<bool> initializeTracking(String? rawInstallReferrer) =>
    tracker.initialize(installReferrerString: rawInstallReferrer);
```

Set both Dart build defines, handle tracking consent before initialization,
and reuse one wrapper instance per process. Pass the full raw install
referrer or null if unavailable. A mobile build does not keep its API key
secret. Use a distinct MMP key for each app.

The wrapper checks GET before starting the SDK. POST reports the result
or skipped initialization, and the decision is cached locally. Requests
that fail can be retried with the same install ID. A cached denial skips
SDK startup. If POST denies after GET allowed startup, the SDK already
started in the current process.

Exclude `mmp_mytracker_install.json` and its `.tmp` file from backups if a
reinstall should always start with a fresh decision. The legacy constructor
still supports deployments that route requests through their own backend.

See the [Flutter integration guide](https://mmp.earnok.site/docs/flutter).

## Track events

Use the same wrapper instance throughout the app. The wrapper includes
`mytracker_sdk` as a dependency, so your app only needs to import
`package:mmp_mytracker/mmp_mytracker.dart`.

```dart
if (await tracker.initialize(installReferrerString: rawInstallReferrer)) {
  await tracker.trackEvent('onboarding_completed', params: {'step': 'done'});
  await tracker.trackLoginEvent('user-123');
}
```

The wrapper also forwards registration, invite, and level events, plus
`flush`, `getInstanceId`, `handleDeeplink`, and `setAttributionListener`.
Register attribution listeners after approval. Event calls made before
approval or after denial are skipped without buffering. You can configure
SDK settings before calling `initialize` through `trackerConfig`,
`trackerParams`, and `setDebugMode`.
