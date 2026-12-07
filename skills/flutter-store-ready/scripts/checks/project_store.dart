part of '../project_report.dart';

// ------------------------------------------------------- store requirements

void _checkStoreRequirements() {
  final all = _libSources().values.join('\n');
  final hasAccounts = RegExp(
    r'signUp|register\(|createUserWithEmailAndPassword|signIn|login\(|logIn\(',
  ).hasMatch(all);
  _hasAccounts = hasAccounts;
  if (!hasAccounts) {
    _add(
      _sStore,
      'Account rules',
      Level.pass,
      'No sign-in or sign-up found in the code, so the account rules were not applied: in-app account deletion, reviewer test account, deletion described in the privacy policy. If the app does have accounts (e.g. through a web view), apply them by hand.',
    );
  }
  if (hasAccounts) {
    final deletion = RegExp(
      r'deleteAccount|delete_account|deleteUser|user\.delete\(|currentUser\?\.delete\(|removeAccount',
    ).hasMatch(all);
    _add(
      _sStore,
      'In-app account deletion',
      deletion ? Level.pass : Level.fail,
      deletion
          ? 'Users can delete their account in the app.'
          : 'The app has accounts but no account deletion (required by Google Play and the App Store).',
      deletion
          ? null
          : 'Add "Delete account" in settings: backend call + wipe local data; also publish a web deletion URL.',
    );

    // Reviewers cannot test what is behind a login.
    _add(
      _sStore,
      'Test account for store review (the app has sign-in)',
      Level.manual,
      'Create a dedicated reviewer account and give it to both stores: '
          'Google Play Console > App content > App access ("All or some functionality is restricted") and '
          'App Store Connect > App Review Information > Sign-in required. '
          'It must never expire, already contain sample data, need no SMS / e-mail code (or explain how to get one), '
          'and work from abroad. Keep the backend running during review. '
          'A missing or broken reviewer login is one of the most common rejections on both stores.',
      'If parts of the app work without an account, say so in the review notes. If the app sells subscriptions, say how the reviewer reaches the paywall.',
    );

    if (deletion) _checkDeletionIsDocumented();
  }
  final privacy = RegExp(
    r'privacy[ _-]?(?:policy|notice|url)|privacyPolicy|gizlilik|kvkk|datenschutz',
    caseSensitive: false,
  ).hasMatch(all);
  _add(
    _sStore,
    'Privacy policy link in the app',
    privacy ? Level.pass : Level.warn,
    privacy ? 'Found.' : 'No privacy policy link inside the app.',
    privacy
        ? null
        : 'Add a "Privacy policy" item in settings that opens your public policy URL (url_launcher).',
  );
  final l10n =
      _pubspec.contains('flutter_localizations') ||
      _pubspec.contains('material_ui') &&
          all.contains('GlobalMaterialLocalizations') ||
      File('$_root/l10n.yaml').existsSync() ||
      all.contains('AppLocalizations');
  _add(
    _sStore,
    'Localization',
    l10n ? Level.pass : Level.warn,
    l10n
        ? 'Localization is set up.'
        : 'No localization: dates, numbers and system widgets stay in English.',
    l10n ? null : 'Add localization delegates and supportedLocales.',
  );
}

/// The stores require the privacy policy to say that an account can be
/// deleted, how, and what happens to the data. When the legal text ships in
/// the app it can be read; otherwise it is a manual task.
void _checkDeletionIsDocumented() {
  final legalName = RegExp(
    r'legal|privacy|gizlilik|terms|sozlesme|sözleşme|policy|kvkk|kullanim|kullanım',
    caseSensitive: false,
  );
  final texts = <String, String>{
    for (final MapEntry(key: path, value: src) in _libSources().entries)
      if (legalName.hasMatch(path.split('/').last) &&
          src.length > 1500 &&
          (src.contains("'''") || src.contains('"""')))
        path: src,
  };
  final assets = Directory('$_root/assets');
  if (assets.existsSync()) {
    for (final f in listTree(assets, recursive: true).whereType<File>()) {
      final name = f.path.split(RegExp(r'[\\/]')).last;
      if (!RegExp(r'\.(md|txt|html?|json)$').hasMatch(name) ||
          !legalName.hasMatch(name) ||
          f.lengthSync() > 400000) {
        continue;
      }
      texts[f.path.substring(_root.length + 1).replaceAll(r'\', '/')] = f
          .readAsStringSync();
    }
  }
  const title = 'Privacy policy / terms describe account deletion';
  if (texts.isEmpty) {
    _add(
      _sStore,
      title,
      Level.manual,
      'The app lets users delete their account, and the legal text is not shipped in the app, so it could not be read. '
          'Open your privacy policy and terms pages and check they say: that the account can be deleted and where (in-app path + a web address for people who uninstalled), '
          'which data is deleted, what is kept and for how long (e.g. invoices), and whom to contact.',
      'Google Play also asks for the web deletion URL in the Data safety form; App Store Connect asks about it in App Privacy.',
    );
    return;
  }
  final mention = RegExp(
    r'(?:hesab|hesap|account|üyeli|uyeli)[^.\n]{0,160}(?:sil|delet|remov|kapat|erase)'
    r'|(?:sil\w*|delet\w*|remov\w*|eras\w*)[^.\n]{0,160}(?:hesab|hesap|account|üyeli|uyeli)',
    caseSensitive: false,
  );
  final documented = texts.entries
      .where((e) => mention.hasMatch(e.value))
      .map((e) => e.key)
      .toList();
  _add(
    _sStore,
    title,
    documented.isNotEmpty ? Level.pass : Level.warn,
    documented.isNotEmpty
        ? 'Account deletion is described in ${documented.join(', ')}. Keep the public web copy of the policy identical.'
        : 'The app lets users delete their account, but the legal text in ${texts.keys.join(', ')} does not mention it.',
    documented.isNotEmpty
        ? null
        : 'Add a section: how to delete the account (in-app path + web address), which data is deleted, what is kept and for how long, contact. Update the public web page too.',
  );
}

// ----------------------------------------------------------- store policies
//
// Rules that depend on what the app contains (purchases, ads, user content,
// AI, SDKs that collect data). Each block only runs when the feature is
// found. Everything here is a heuristic over pubspec.yaml and lib/, so
// nothing is blocking: see STORE-POLICIES.md.

bool _pkg(String name) =>
    RegExp('^\\s+${RegExp.escape(name)}:', multiLine: true).hasMatch(_pubspec);

List<String> _pkgs(Iterable<String> names) => names.where(_pkg).toList();

/// SDK → what it collects, in the words of the Play Data safety form and
/// Apple's App Privacy labels. A starting point: each SDK publishes its own
/// disclosure page.
const _sdkData = <String, String>{
  'firebase_analytics': 'app interactions, device or other IDs, diagnostics',
  'firebase_crashlytics': 'crash logs, diagnostics, device or other IDs',
  'sentry_flutter': 'crash logs, diagnostics, device or other IDs',
  'firebase_performance': 'performance diagnostics',
  'firebase_messaging': 'device or other IDs (push token)',
  'onesignal_flutter': 'device or other IDs (push token), app interactions',
  'google_mobile_ads':
      'advertising ID, app interactions, approximate location, diagnostics — shared with Google for advertising',
  'facebook_app_events':
      'advertising ID, app interactions, device or other IDs',
  'appsflyer_sdk': 'advertising ID, app interactions, device or other IDs',
  'adjust_sdk': 'advertising ID, app interactions, device or other IDs',
  'firebase_auth':
      'e-mail address, user IDs (name / phone if you ask for them)',
  'google_sign_in': 'e-mail address, name, user IDs',
  'sign_in_with_apple': 'e-mail address, name, user IDs',
  'geolocator': 'precise or approximate location',
  'location': 'precise or approximate location',
  'image_picker': 'photos / videos, if they are uploaded',
  'camera': 'photos / videos, if they are uploaded',
  'record': 'voice or sound recordings, if they are uploaded',
  'flutter_contacts': 'contacts, if they leave the device',
  'contacts_service': 'contacts, if they leave the device',
  'in_app_purchase':
      'purchase history — only if your app or server records purchases (a flag kept on the device is not collected)',
  'purchases_flutter':
      'purchase history, user IDs (RevenueCat stores purchases on its servers)',
  'flutter_stripe': 'payment info (processed by Stripe), purchase history',
  'device_info_plus': 'device or other IDs, if they are sent to your server',
  'health': 'health and fitness data',
};

void _checkStorePolicies() {
  const section = 'Store policy';
  final all = _libSources().values.join('\n');

  // --- in-app purchases
  final iap = _pkgs([
    'in_app_purchase',
    'purchases_flutter',
    'flutter_inapp_purchase',
    'adapty_flutter',
    'qonversion_flutter',
  ]);
  if (iap.isNotEmpty) {
    final restore = RegExp(
      r'restorePurchases\(|restoreTransactions\(|\.restore\w*\(|getAvailablePurchases\(|queryPastPurchases\(',
    ).hasMatch(all);
    _add(
      section,
      'Restore purchases',
      restore ? Level.pass : Level.warn,
      restore
          ? 'The app can restore earlier purchases (${iap.join(', ')}).'
          : 'In-app purchases (${iap.join(', ')}) but no restore call found. Apple rejects apps whose non-consumable purchases or subscriptions cannot be restored (guideline 3.1.1). Not needed when everything is consumable.',
      restore
          ? null
          : 'Add a visible "Restore purchases" button on the paywall or in settings that calls restorePurchases().',
    );
    _add(
      section,
      'Paywall tells the user what they pay',
      Level.manual,
      'Open the purchase screen and check, before the buy button: the price from the store (not hard-coded), what the user gets, '
          'for subscriptions the billing period, that it renews automatically and how to cancel, trial length and the price after it, '
          'and working links to the Terms of use (EULA) and the Privacy policy. The total billed amount must be at least as prominent as a per-month figure.',
      'Missing terms or links on the paywall are a routine rejection on both stores.',
    );
  }

  // --- ads: consent before the SDK starts
  final ads = _pkgs([
    'google_mobile_ads',
    'applovin_max',
    'unity_ads_plugin',
    'facebook_audience_network',
    'ironsource_mediation',
  ]);
  if (ads.isNotEmpty) {
    final consent = RegExp(
      r'ConsentInformation|ConsentForm|requestConsentInfoUpdate|UserMessagingPlatform|ConsentManager|\bconsent\w*\(',
    ).hasMatch(all);
    _add(
      section,
      'Ads: consent before the ad SDK starts',
      consent ? Level.pass : Level.warn,
      consent
          ? 'A consent flow is present (${ads.join(', ')}). Check that the ad SDK is initialized only after it finishes.'
          : 'Ad SDK (${ads.join(', ')}) with no consent flow in the code. For users in the EEA, the UK and Switzerland Google requires consent collected by a certified consent platform (e.g. its UMP SDK) before ads are requested; without it ads are limited or not served there, and it is a policy violation.',
      consent
          ? null
          : 'Run the UMP flow (ConsentInformation.requestConsentInfoUpdate → load and show the form) before MobileAds.initialize(). On iOS show the tracking prompt before as well.',
    );
    _add(
      section,
      'Ads: placement',
      Level.manual,
      'Check on a device: no full-screen ad at app launch or when leaving the app, interstitials only at natural breaks and closable, rewarded ads only when the user chooses them, no ads that look like app buttons, and none in apps for children unless the SDK is certified for families.',
    );
  }

  // --- user-generated content
  final ugcFiles = _libSources().keys
      .where(
        (p) => RegExp(
          // whole words in the file name: `feedback.dart` is not a feed
          r'(^|_)(chat|comments?|forum|feed|messages?|posts?|reviews?|yorum\w*|sohbet)(_|\.dart$)',
          caseSensitive: false,
        ).hasMatch(p.split('/').last),
      )
      .toList();
  final ugcSdk = _pkgs([
    'stream_chat_flutter',
    'flutter_chat_ui',
    'dash_chat_2',
    'sendbird_chat_sdk',
    'cometchat_sdk',
  ]);
  if (ugcFiles.isNotEmpty || ugcSdk.isNotEmpty) {
    final moderation = RegExp(
      r'report|block|flag|şikayet|sikayet|engelle|bildir',
      caseSensitive: false,
    ).hasMatch(all);
    _add(
      section,
      'User content: report and block',
      moderation ? Level.pass : Level.warn,
      moderation
          ? 'Report / block wording found. Check that each piece of user content can be reported and each user blocked.'
          : 'The app seems to show content written by users (${_list([...ugcSdk, ...ugcFiles], 4)}) but has no report or block action. Both stores require: a way to report content, a way to block users, filtering of objectionable material, and a published contact (Apple guideline 1.2, Google Play user-generated content policy).',
      moderation
          ? null
          : 'Add "Report" on every message / post / profile and "Block user"; act on reports quickly. Ignore this if users only see their own content.',
    );
  }

  // --- generative AI
  final aiSdk = _pkgs([
    'google_generative_ai',
    'firebase_ai',
    'firebase_vertexai',
    'dart_openai',
    'openai_dart',
    'anthropic_sdk_dart',
    'langchain',
    'flutter_gemini',
  ]);
  final aiEndpoint = RegExp(
    r'api\.openai\.com|api\.anthropic\.com|generativelanguage\.googleapis\.com|chat/completions',
  ).hasMatch(all);
  if (aiSdk.isNotEmpty || aiEndpoint) {
    _add(
      section,
      'AI features: disclosure, consent, reporting',
      Level.manual,
      'The app talks to a generative AI service${aiSdk.isEmpty ? '' : ' (${aiSdk.join(', ')})'}. Check: (1) before personal data is sent to a third-party AI the app says who receives it and asks for permission (Apple guideline 5.1.2(i)); '
          '(2) users can report or flag offensive generated content inside the app (Google Play AI-generated content policy); '
          '(3) the privacy policy and the store data forms name the AI provider; (4) the reviewer account can reach every AI feature.',
      'Never ship the provider API key in the app: call the AI service through your own backend.',
    );
  }

  // --- what the SDKs collect
  final collected = [
    if (_hasAccounts)
      'your own sign-in → e-mail address, user IDs (plus every profile field you store)',
    for (final MapEntry(key: pkg, value: data) in _sdkData.entries)
      if (_pkg(pkg)) '$pkg → $data',
  ];
  if (collected.isNotEmpty) {
    _add(
      section,
      'Data your SDKs collect (declare it in both stores)',
      Level.manual,
      'From pubspec.yaml, at least: ${collected.join('; ')}. '
          'Add what the app itself sends to your server (account details, form fields, content). '
          'The Play Data safety form, Apple App Privacy labels and your privacy policy must all say the same thing.',
      'A form that says "no data collected" while an analytics, ads or crash SDK is installed is a common reason for removal.',
    );
  }

  // --- external payment for digital goods (Android side; iOS is in the App Store audit)
  final payments = _pkgs([
    'flutter_stripe',
    'stripe_payment',
    'razorpay_flutter',
    'flutter_paypal',
    'iyzico',
  ]);
  if (payments.isNotEmpty && iap.isEmpty) {
    _add(
      section,
      'Payments outside the store billing',
      Level.manual,
      'Payment SDK (${payments.join(', ')}) and no in-app purchase plugin. Fine for physical goods and real-world services. Digital content, subscriptions and feature unlocks must go through Google Play Billing and Apple in-app purchase (regional exceptions exist; check the current rules for your countries).',
    );
  }

  // --- traces of development
  final devHosts = <String>[];
  final reviewerChecks = <String>[];
  final hostPattern = RegExp(
    r'''['"](?:https?|wss?)://(?:localhost|127\.0\.0\.1|10\.0\.2\.2|192\.168\.\d+\.\d+|[^'"/\s]*(?:staging|ngrok)[^'"/\s]*)''',
  );
  final guard = RegExp(
    r'kDebugMode|kReleaseMode|kProfileMode|fromEnvironment|assert\(|forbidden:allow'
    r'|\b(?:is|in)(?:Release|Debug|Prod|Production|Dev)(?:Mode|Build)?\b',
  );
  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    final src = parsed.raw;
    for (final m in hostPattern.allMatches(src)) {
      if (parsed.isAllowed(m.start)) continue;
      final before = parsed.codeOnly.substring(
        (m.start - 240).clamp(0, m.start),
        (m.end + 80).clamp(0, parsed.codeOnly.length),
      );
      if (!guard.hasMatch(before)) {
        devHosts.add('$path:${parsed.lineOf(m.start)}');
      }
    }
    for (final m in RegExp(
      r'\b(?:isTestFlight|sandboxReceipt|isReviewer|appleReview|googleReview|reviewMode|isInReview)\b',
    ).allMatches(parsed.codeOnly)) {
      if (parsed.isAllowed(m.start)) continue;
      reviewerChecks.add('$path:${parsed.lineOf(m.start)}');
    }
  }
  _add(
    section,
    'No development servers in release code',
    devHosts.isEmpty ? Level.pass : Level.warn,
    devHosts.isEmpty
        ? 'No localhost / LAN / staging address reaches a release build unguarded.'
        : 'Local or staging addresses that are not limited to debug builds: ${_list(devHosts)}',
    devHosts.isEmpty
        ? null
        : 'Read the address from the build configuration, or guard it with kReleaseMode / kDebugMode.',
  );
  if (reviewerChecks.isNotEmpty) {
    _add(
      section,
      'Behaves the same for reviewers',
      Level.warn,
      'Code that detects review / TestFlight / sandbox: ${_list(reviewerChecks)}. Showing reviewers something different from real users is grounds for removal (Apple guideline 2.3.1).',
      'Remove it, unless it only selects the sandbox purchase environment.',
    );
  }
}

// ------------------------------------------------ navigation & permissions

void _checkNavigationAndPermissions() {
  const section = 'Navigation & permissions';
  final tests = _testSources().values.join('\n');
  final all = _allCodeOnly();

  // Android back button: nested navigation is where it goes wrong.
  final nested = RegExp(
    r'BottomNavigationBar|NavigationBar\(|NavigationRail|IndexedStack|StatefulShellRoute|TabBarView|AutoTabsScaffold|CupertinoTabScaffold',
  ).hasMatch(all);
  if (nested) {
    final tested = RegExp(
      r'handlePopRoute|pageBack\(|maybePop|PopScope|BackButton',
    ).hasMatch(tests);
    _add(
      section,
      'Back button tested (tabs / nested pages)',
      tested ? Level.pass : Level.warn,
      tested
          ? 'A test presses the system back button.'
          : 'The app has tabs or nested navigation and no test presses the Android back button. Typical bug: back on a second-level page closes the app instead of going up.',
      tested
          ? null
          : 'Add a widget test: open a nested page, call `tester.binding.handlePopRoute()`, expect the parent page (NAVIGATION-AND-LIFECYCLE.md).',
    );
  }

  // Predictive back (Android 16 / targetSdk 36): WillPopScope is deprecated
  // and breaks system predictive back gestures; PopScope replaces it.
  if (_profile.hasAndroid) {
    final willPop = <String>[];
    var usesPopScope = false;
    for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
      final code = parsed.codeOnly;
      usesPopScope |= RegExp(r'\bPopScope\s*(?:<|\()').hasMatch(code);
      for (final m in RegExp(r'\bWillPopScope\s*\(').allMatches(code)) {
        if (parsed.isAllowed(m.start)) continue;
        willPop.add('$path:${parsed.lineOf(m.start)}');
      }
    }
    if (willPop.isNotEmpty) {
      _add(
        section,
        'Predictive back (PopScope)',
        Level.warn,
        'Deprecated WillPopScope used at ${_list(willPop)}. WillPopScope breaks Android predictive back gestures (enabled by default when targeting Android 16 / API 36).',
        'Replace WillPopScope with PopScope (canPop / onPopInvokedWithResult).',
      );
    } else if (usesPopScope) {
      _add(
        section,
        'Predictive back (PopScope)',
        Level.pass,
        'Uses PopScope (compatible with Android predictive back).',
      );
    }
  }

  // Permission prompts at launch.
  final request = RegExp(
    r'Permission\.\w+\.request\(|\.requestPermission\(|requestNotificationsPermission\(|requestTrackingAuthorization\(|requestPermissions\(',
  );
  final atLaunch = [
    for (final MapEntry(key: path, value: parsed) in _parsedLib().entries)
      if (RegExp(
            r'(^|/)(main|bootstrap|app|splash\w*)\.dart$',
          ).hasMatch(path) &&
          request.hasMatch(parsed.codeOnly))
        path,
  ];
  if (request.hasMatch(all)) {
    _add(
      section,
      'Permissions are asked when needed, not at launch',
      atLaunch.isEmpty ? Level.pass : Level.warn,
      atLaunch.isEmpty
          ? 'No permission prompt in the start-up files.'
          : 'A permission is requested while the app starts (${_list(atLaunch)}). Users deny prompts they do not understand, and App Review rejects apps that ask before the feature is used.',
      atLaunch.isEmpty
          ? null
          : 'Ask at the moment the feature is used, after a sentence that explains why — and only for the users / roles that need it.',
    );
  }

  // A global full-width button style breaks every Row that holds a button.
  final wideButtons = <String>[];
  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    if (!RegExp(r'ThemeData\s*\(').hasMatch(parsed.codeOnly)) continue;
    for (final m in RegExp(
      r'minimumSize\s*:\s*(?:const\s+)?(?:Size\.fromHeight\(|Size\(\s*double\.infinity)',
    ).allMatches(parsed.codeOnly)) {
      if (!parsed.enclosingCalls(m.start).any((c) => c.endsWith('ThemeData'))) {
        continue;
      }
      wideButtons.add('$path:${parsed.lineOf(m.start)}');
    }
  }
  if (wideButtons.isNotEmpty) {
    _add(
      _sUi,
      'Theme does not force full-width buttons',
      Level.warn,
      'The theme makes every button as wide as possible (${_list(wideButtons)}). A button placed next to a title in a Row then takes the whole row and the title wraps letter by letter, worst with large text.',
      'Keep the theme at a minimum height only (e.g. Size(64, 48)); make a button full-width where it is used (SizedBox(width: double.infinity) or Expanded).',
    );
  }

  // Two clients sharing one rotating refresh token.
  final background = _pkgs([
    'workmanager',
    'flutter_background_service',
    'background_fetch',
    'flutter_background_geolocation',
    'background_locator_2',
    'flutter_foreground_task',
  ]);
  // Push alone is not background work; a background message handler is.
  if (all.contains('onBackgroundMessage(')) {
    background.add('firebase_messaging background handler');
  }
  if (background.isNotEmpty &&
      RegExp(r'refresh_?[Tt]oken|refreshToken|/refresh').hasMatch(all)) {
    _add(
      section,
      'Background work and the sign-in session',
      Level.manual,
      'The app refreshes its sign-in token and also runs code in the background (${background.join(', ')}). Background code runs in a separate isolate with its own HTTP client: if both refresh the same rotating token at the same moment, the server sees a reused token and signs the user out. '
          'Check that background requests use their own session / token, or never refresh (they skip the request and let the app refresh).',
    );
  }
}
