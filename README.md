# MMP MyTracker wrapper

Add the package to your app's `pubspec.yaml`:

```yaml
dependencies:
  mmp_mytracker:
    git:
      url: https://github.com/apayprojects/mmp-mytracker-flutter.git
      ref: main
```

Import `package:mmp_mytracker/mmp_mytracker.dart`.
Use one wrapper instance per app process. Call it after your app has handled
any tracking consent requirements.

```dart
final tracker = MmpMyTracker(
  sdkKey: const String.fromEnvironment('MYTRACKER_SDK_KEY'),
  backendOrigin: Uri.parse(const String.fromEnvironment('MMP_BACKEND_ORIGIN')),
);
final approved = await tracker.initialize(installReferrerString: rawInstallReferrer);
```

Set the two build defines in your app configuration. The SDK key is the
MyTracker mobile SDK key. The backend origin serves the fixed
`/v1/mytracker/init` path for GET and POST. It forwards requests to
`https://mmp.earnok.site` using the app's MMP
bearer credential kept on the server, and preserves the HTTP status and
boolean response. If your backend needs app-session headers, provide them
using `backendHeaders`.

Pass the full raw install referrer from your app, or null if unavailable. The backend must forward installReferrerString on both requests.

The wrapper persists a generated install ID, reports a GET denial with initialized: false and caches the denial after reporting,
and caches the POST result after an allowed initialization attempt. It resumes
a pending POST using the saved ID and SDK outcome. A cached approval allows SDK
initialization on later app processes without consulting the API again. A
cached denial blocks initialization on later launches. Network errors are
retryable and never become a cached denial.

The state lives in app-private Application Support storage. App data clearing
also clears the decision. If the app restores data from cloud backup or device
transfer, exclude `mmp_mytracker_install.json` and its `.tmp` file from
backup to avoid restoring a decision after reinstall. The initial POST result
cannot undo an SDK initialization already allowed by GET in that process.
