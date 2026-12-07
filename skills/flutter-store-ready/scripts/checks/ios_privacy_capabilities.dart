part of '../app_store_readiness.dart';

// ------------------------------------------------ transport & export rules

void _checkTransportAndCompliance(String plist) {
  const area = 'Network & export compliance';
  final arbitrary = RegExp(
    r'<key>NSAllowsArbitraryLoads</key>\s*<true\s*/>',
  ).hasMatch(plist);
  final insecureDomains = RegExp(
    r'<key>NSExceptionAllowsInsecureHTTPLoads</key>\s*<true\s*/>',
  ).allMatches(plist).length;
  _add(
    area,
    'App Transport Security',
    arbitrary ? Status.fail : (insecureDomains > 0 ? Status.warn : Status.pass),
    arbitrary
        ? 'NSAllowsArbitraryLoads = true allows plain HTTP everywhere; App Review asks for a justification.'
        : insecureDomains > 0
        ? '$insecureDomains domain(s) allow insecure HTTP.'
        : 'HTTPS only.',
    arbitrary || insecureDomains > 0
        ? 'Remove the exception and serve everything over HTTPS.'
        : null,
  );
  final encryption = plist.contains('ITSAppUsesNonExemptEncryption');
  _add(
    area,
    'Export compliance key',
    encryption ? Status.pass : Status.warn,
    encryption
        ? 'ITSAppUsesNonExemptEncryption is set.'
        : 'Missing: App Store Connect asks the export-compliance question on every upload and the build waits until someone answers.',
    encryption
        ? null
        : 'Add ITSAppUsesNonExemptEncryption to Info.plist: <false/> when the app only uses HTTPS and the operating system\'s crypto. This is a legal declaration: decide it yourself.',
  );
}

// -------------------------------------------------------- permission texts

void _checkPermissionTexts(String plist) {
  const area = 'Permissions';
  const required = <String, List<String>>{
    'camera': ['NSCameraUsageDescription', 'NSMicrophoneUsageDescription'],
    'mobile_scanner': ['NSCameraUsageDescription'],
    'qr_code_scanner': ['NSCameraUsageDescription'],
    'geolocator': ['NSLocationWhenInUseUsageDescription'],
    'location': ['NSLocationWhenInUseUsageDescription'],
    'google_maps_flutter': ['NSLocationWhenInUseUsageDescription'],
    'record': ['NSMicrophoneUsageDescription'],
    'flutter_sound': ['NSMicrophoneUsageDescription'],
    'speech_to_text': [
      'NSMicrophoneUsageDescription',
      'NSSpeechRecognitionUsageDescription',
    ],
    'local_auth': ['NSFaceIDUsageDescription'],
    'contacts_service': ['NSContactsUsageDescription'],
    'flutter_contacts': ['NSContactsUsageDescription'],
    'flutter_blue_plus': ['NSBluetoothAlwaysUsageDescription'],
    'flutter_reactive_ble': ['NSBluetoothAlwaysUsageDescription'],
    'app_tracking_transparency': ['NSUserTrackingUsageDescription'],
    'health': ['NSHealthShareUsageDescription'],
    'nfc_manager': ['NFCReaderUsageDescription'],
  };
  const recommended = <String, List<String>>{
    'image_picker': [
      'NSCameraUsageDescription',
      'NSPhotoLibraryUsageDescription',
    ],
    'image_gallery_saver': ['NSPhotoLibraryAddUsageDescription'],
    'gal': ['NSPhotoLibraryAddUsageDescription'],
    'device_calendar': ['NSCalendarsFullAccessUsageDescription'],
  };
  List<String> missing(Map<String, List<String>> table) {
    final out = <String>{};
    for (final MapEntry(key: pkg, value: keys) in table.entries) {
      final actual = _profile.matchedPackage(pkg);
      if (actual == null) continue;
      for (final key in keys) {
        if (!plist.contains('<key>$key</key>')) {
          out.add('$key (for $actual)');
        }
      }
    }
    return out.toList();
  }

  final hard = missing(required);
  final soft = missing(recommended);
  if (hard.isNotEmpty) {
    _add(
      area,
      'Permission usage descriptions',
      Status.fail,
      'Missing in Info.plist: ${hard.join(', ')}. iOS kills the app the moment it asks for the permission, and App Review rejects it.',
      'Add each key with a sentence that says what the app does with the data.',
    );
  }
  if (soft.isNotEmpty) {
    _add(
      area,
      'Permission usage descriptions (depending on use)',
      Status.warn,
      'Not in Info.plist: ${soft.join(', ')}. Needed as soon as that feature of the plugin is used.',
      'Add the keys for the features you use.',
    );
  }
  if (hard.isEmpty && soft.isEmpty) {
    _add(
      area,
      'Permission usage descriptions',
      Status.pass,
      'Every known plugin has its Info.plist keys.',
    );
  }

  final vague = <String>[];
  for (final m in RegExp(
    r'<key>(NS\w+UsageDescription|NFCReaderUsageDescription)</key>\s*<string>([^<]*)</string>',
  ).allMatches(plist)) {
    final text = m.group(2)!.trim();
    if (text.length < 20 ||
        RegExp(
          r'todo|lorem|^this app (needs|requires|uses)[^,.]*\.?$|^need|^required|^gerekli|izin gerek',
          caseSensitive: false,
        ).hasMatch(text)) {
      vague.add('${m.group(1)}: "$text"');
    }
  }
  if (vague.isNotEmpty) {
    _add(
      area,
      'Permission texts explain the purpose',
      Status.warn,
      'Too short or generic (App Review rejects these under guideline 5.1.1): ${vague.join('; ')}',
      'Say what the user gets: "Take a photo of your receipt to attach it to an expense." Localize it in InfoPlist.strings.',
    );
  }
  if (_profile.hasPackage('permission_handler')) {
    _add(
      area,
      'permission_handler',
      Status.manual,
      'permission_handler compiles in every permission API by default; App Review then asks for usage descriptions you do not need.',
      'Enable only the permissions you use via the GCC_PREPROCESSOR_DEFINITIONS macros in ios/Podfile (see the plugin README).',
    );
  }
}

// ------------------------------------------------------------------ privacy

void _checkPrivacy(String plist, String pbx) {
  const area = 'Privacy';
  final appDir = _profile.iosAppDir ?? 'ios/Runner';
  final manifest = File('$_root/$appDir/PrivacyInfo.xcprivacy');
  final bundled = pbx.contains('PrivacyInfo.xcprivacy');
  _add(
    area,
    'Privacy manifest',
    manifest.existsSync() ? (bundled ? Status.pass : Status.fail) : Status.warn,
    manifest.existsSync()
        ? (bundled
              ? 'PrivacyInfo.xcprivacy is part of the app target.'
              : '$appDir/PrivacyInfo.xcprivacy exists but is not in the Xcode project, so it is not shipped.')
        : 'No app privacy manifest. Required when your own code uses "required reason" APIs (UserDefaults, file timestamps, disk space, boot time) or collects data.',
    manifest.existsSync() && bundled
        ? null
        : 'In Xcode: File > New > File > App Privacy, select your app target (creating the file by hand does not add it to the project).',
  );
  _checkTrackingAndAds(plist);
}

void _checkTrackingAndAds(String plist) {
  const area = 'Privacy';
  final present = _profile.matchedPackages([
    'google_mobile_ads',
    'facebook_app_events',
    'appsflyer_sdk',
    'adjust_sdk',
    'applovin_max',
    'unity_ads_plugin',
    'branch_flutter_sdk',
  ]);
  final prompt =
      _codeContains('requestTrackingAuthorization') ||
      _codeContains('requestTrackingPermissionsAsync');
  final key = plist.contains('NSUserTrackingUsageDescription');
  if (prompt && !key) {
    _add(
      area,
      'Tracking prompt without its Info.plist text',
      Status.fail,
      'The app calls the ATT tracking prompt but Info.plist has no NSUserTrackingUsageDescription: iOS terminates the app when the prompt is requested.',
      'Add NSUserTrackingUsageDescription with a sentence that explains what tracking is used for.',
    );
  } else if (present.isNotEmpty && !prompt && !key) {
    _add(
      area,
      'App Tracking Transparency',
      Status.manual,
      'Ad / attribution SDKs (${present.join(', ')}) and no tracking prompt: the app does not track on iOS (the advertising ID stays unavailable, ads are limited to non-tracking ones). '
          'Make sure the SDK is configured that way and that App Store Connect > App Privacy says "not used for tracking".',
    );
  } else if (present.isNotEmpty) {
    final att = key;
    _add(
      area,
      'App Tracking Transparency',
      att ? Status.pass : Status.warn,
      att
          ? 'NSUserTrackingUsageDescription is set (SDKs: ${present.join(', ')}). The ATT prompt must be shown before any tracking starts.'
          : 'Advertising / attribution SDKs (${present.join(', ')}) without NSUserTrackingUsageDescription. Tracking users without the ATT prompt is a rejection reason (guideline 5.1.2).',
      att
          ? null
          : 'Add the ATT prompt + Info.plist key and ask before initializing the SDK — or configure the SDK not to track.',
    );
    if (att && !prompt) {
      _add(
        area,
        'Tracking prompt is actually shown',
        Status.warn,
        'NSUserTrackingUsageDescription is set, but the app code never calls requestTrackingAuthorization(): the user is never asked, so the SDK must not track.',
        'Request tracking authorization before the ad / attribution SDK starts, or remove the key if you do not track.',
      );
    }
  }
  final admobPkg = _profile.matchedPackage('google_mobile_ads');
  if (admobPkg != null && !plist.contains('GADApplicationIdentifier')) {
    _add(
      area,
      'AdMob application id',
      Status.fail,
      '$admobPkg is installed but GADApplicationIdentifier is not in Info.plist: the app crashes at launch.',
      'Add GADApplicationIdentifier with your AdMob app id.',
    );
  }
}

void _checkNativeKeys() {
  final mapsPkg = _profile.matchedPackage('google_maps_flutter');
  if (mapsPkg == null) return;
  final appDir = _profile.iosAppDir ?? 'ios/Runner';
  final dir = Directory('$_root/$appDir');
  if (!dir.existsSync()) return;
  final native = listTree(dir, recursive: true)
      .whereType<File>()
      .where(
        (f) =>
            f.path.endsWith('.swift') ||
            f.path.endsWith('.m') ||
            f.path.endsWith('.mm'),
      )
      .map((f) => f.readAsStringSync())
      .join('\n');
  final ok = native.contains('provideAPIKey');
  _add(
    'Capabilities & review guidelines',
    'Google Maps API key (iOS)',
    ok ? Status.pass : Status.fail,
    ok
        ? 'GMSServices.provideAPIKey is called. Restrict the key to this bundle id in Google Cloud.'
        : '$mapsPkg is installed but AppDelegate never calls GMSServices.provideAPIKey: the map stays blank on iOS.',
    ok
        ? null
        : 'In $appDir/AppDelegate: import GoogleMaps and call GMSServices.provideAPIKey("…") at launch.',
  );
}

// ------------------------------------------------- capabilities & guidelines

void _checkCapabilities(String plist, String entitlements) {
  const area = 'Capabilities & review guidelines';
  final logins = _profile.matchedPackages([
    'google_sign_in',
    'flutter_facebook_auth',
    'twitter_login',
    'flutter_login_facebook',
    'kakao_flutter_sdk',
  ]);
  final apple = _profile.hasPackage('sign_in_with_apple');
  if (logins.isNotEmpty && !apple) {
    _add(
      area,
      'Sign in with Apple',
      Status.warn,
      'Third-party login (${logins.join(', ')}) without Sign in with Apple. Guideline 4.8 requires an equivalent privacy-focused login option; Sign in with Apple is the usual way to satisfy it.',
      'Add Sign in with Apple (and the capability in Xcode), unless the app only uses your company\'s own accounts.',
    );
  }
  if (apple) {
    final ok = entitlements.contains('com.apple.developer.applesignin');
    _add(
      area,
      'Sign in with Apple capability',
      ok ? Status.pass : Status.fail,
      ok
          ? 'Entitlement present.'
          : 'Sign in with Apple is installed but the entitlement com.apple.developer.applesignin is missing: sign-in fails at runtime.',
      ok
          ? null
          : 'Xcode > Signing & Capabilities > + Capability > Sign in with Apple.',
    );
  }

  final pushSdks = _profile.matchedPackages([
    'firebase_messaging',
    'onesignal_flutter',
    'flutter_apns',
  ]);
  if (pushSdks.isNotEmpty) {
    final ok = entitlements.contains('aps-environment');
    _add(
      area,
      'Push notifications capability',
      ok ? Status.pass : Status.warn,
      ok
          ? 'aps-environment entitlement present.'
          : '${pushSdks.join(', ')} installed but no aps-environment entitlement: no push token is issued on iOS.',
      ok
          ? null
          : 'Xcode > Signing & Capabilities > + Capability > Push Notifications (and Background Modes > Remote notifications).',
    );
  }

  const modeNotes = <String, String>{
    'location':
        'continuous location: must be a core, visible feature; explain it in the review notes.',
    'audio': 'audio must really keep playing/recording in the background.',
    'voip': 'only for real VoIP calls using CallKit.',
    'fetch': 'background fetch: fine, but iOS decides when it runs.',
    'processing': 'needs BGTaskSchedulerPermittedIdentifiers.',
    'bluetooth-central': 'must talk to a real accessory in the background.',
    'external-accessory': 'must talk to a real accessory in the background.',
  };
  for (final mode in _plistArray(plist, 'UIBackgroundModes')) {
    if (mode == 'remote-notification') continue;
    _add(
      area,
      'Background mode: $mode',
      Status.warn,
      modeNotes[mode] ??
          'App Review rejects background modes the app does not visibly need (guideline 2.5.4).',
      'Remove it if it is not essential.',
    );
  }

  final paymentSdks = _profile.matchedPackages([
    'flutter_stripe',
    'stripe_payment',
    'iyzico',
    'pay',
    'flutter_paypal',
    'razorpay_flutter',
  ]);
  final iap =
      _profile.hasPackage('in_app_purchase') ||
      _profile.hasPackage('purchases_flutter');
  if (paymentSdks.isNotEmpty && !iap) {
    _add(
      area,
      'Payments',
      Status.manual,
      'Payment SDK (${paymentSdks.join(', ')}) without in-app purchase. Fine for physical goods and real-world services. Digital content, subscriptions and feature unlocks must use Apple in-app purchase (guideline 3.1.1).',
    );
  }
}
