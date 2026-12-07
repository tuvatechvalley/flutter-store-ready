part of '../project_report.dart';

// ------------------------------------------------------------ error handling

void _checkErrorHandling() {
  final all = _allCodeOnly();
  final flutterError = all.contains('FlutterError.onError');
  final asyncErrors =
      all.contains('PlatformDispatcher.instance.onError') ||
      all.contains('runZonedGuarded') ||
      all.contains('SentryFlutter.init') ||
      all.contains('FirebaseCrashlytics.instance.recordError');
  _add(
    _sErrors,
    'Global error handlers',
    flutterError && asyncErrors ? Level.pass : Level.fail,
    flutterError && asyncErrors
        ? 'Framework and async errors are caught centrally.'
        : 'Missing: ${[if (!flutterError) 'FlutterError.onError', if (!asyncErrors) 'PlatformDispatcher.instance.onError'].join(', ')}. Uncaught errors crash or vanish silently.',
    flutterError && asyncErrors
        ? null
        : 'Add a bootstrap() like templates/starter_app/lib/bootstrap.dart (ERROR-HANDLING.md; for BLoC/Provider see EXISTING-PROJECTS.md).',
  );

  final errorWidget = all.contains('ErrorWidget.builder');
  _add(
    _sErrors,
    'Friendly build-error widget',
    errorWidget ? Level.pass : Level.warn,
    errorWidget
        ? 'ErrorWidget.builder is customized.'
        : 'A widget that throws shows a grey box (release) or red screen (debug).',
    errorWidget ? null : 'Set ErrorWidget.builder to a calm placeholder.',
  );

  final crash = RegExp(
    r'^\s+(sentry_flutter|firebase_crashlytics|bugsnag_flutter|datadog_flutter_plugin|instabug_flutter):',
    multiLine: true,
  ).hasMatch(_pubspec);
  _add(
    _sErrors,
    'Crash reporting',
    crash ? Level.pass : Level.warn,
    crash
        ? 'A crash reporting SDK is installed.'
        : 'No crash reporting: you will not know when the app crashes for users.',
    crash ? null : 'Add sentry_flutter or firebase_crashlytics.',
  );

  final unhandledBuilders = <String>[];
  final whenWithoutError = <String>[];
  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    final code = parsed.codeOnly;
    if ((code.contains('FutureBuilder') || code.contains('StreamBuilder')) &&
        !code.contains('hasError')) {
      unhandledBuilders.add(path);
    }
    for (final m in RegExp(r'\.when\s*\(').allMatches(code)) {
      final openParen = m.end - 1;
      final call = parsed.inspectCallAt(openParen, callee: 'when');
      if (call != null && !call.hasNamed('error')) {
        whenWithoutError.add('$path:${parsed.lineOf(m.start)}');
      }
    }
  }
  _add(
    _sErrors,
    'Loading / error / empty states',
    unhandledBuilders.isEmpty && whenWithoutError.isEmpty
        ? Level.pass
        : Level.warn,
    unhandledBuilders.isEmpty && whenWithoutError.isEmpty
        ? 'Async widgets handle the error state.'
        : 'Error state not handled: ${_list([...unhandledBuilders.map((p) => '$p (FutureBuilder/StreamBuilder without hasError)'), ...whenWithoutError])}',
    unhandledBuilders.isEmpty && whenWithoutError.isEmpty
        ? null
        : 'Every data screen needs loading, error + retry, empty and data states.',
  );
  _checkScreenStates();
}

/// Screen by screen: a screen that fetches data when it opens must show a
/// loading indicator, and a screen that talks to the server must tell the
/// user when that fails. Recognizes Riverpod, BLoC/Cubit, Provider/Listenable
/// and custom project loading/error widgets discovered by [ProjectSemantics].
void _checkScreenStates() {
  final semantics = _semantics();
  final screenFile = RegExp(
    r'class\s+[A-Z]\w*(?:Page|Screen)\s+extends\s+(?!State<)\w+',
  );
  final serverCall = RegExp(
    r'''\.(?:get|post|put|patch|delete)(?:<[^>]*>)?\(\s*['"]/|\bhttps?\.(?:get|post|put|delete)\('''
    r'''|await\s+[^;\n]{0,80}(?:Api\b|Api\.|Api\(|ApiClient|Repository|\bdio\b|Firestore|supabase|graphql)'''
    r'''|\bBloc(?:Builder|Consumer)<|\bcontext\.(?:read|watch)<\w*(?:Bloc|Cubit|Notifier|ViewModel)>''',
  );
  final loadsOnOpen = RegExp(
    r'initState\s*\(|FutureBuilder|StreamBuilder|BlocBuilder|BlocConsumer',
  );
  final extraLoading = [
    for (final w in semantics.customLoadingWidgets) '\\b${RegExp.escape(w)}\\b',
  ];
  final extraError = [
    for (final w in semantics.customErrorWidgets) '\\b${RegExp.escape(w)}\\b',
  ];
  final loadingUi = RegExp(
    [
      r'CircularProgressIndicator|LinearProgressIndicator|RefreshProgressIndicator',
      r'CupertinoActivityIndicator|Shimmer|Skeleton|[Ll]oading|[Yy]ukleniyor|[Yy]ükleniyor',
      r'isBusy|ConnectionState\.waiting|\.when\(|AsyncValueView',
      ...extraLoading,
    ].join('|'),
  );
  final errorUi = RegExp(
    [
      r'hasError|Error(?:View|Widget|State|Message|Text)|\berror\s*[:=]|_error\b',
      r'[Rr]etry|[Tt]ekrar [Dd]ene|[Tt]ry again|AsyncValueView|showSnackBar',
      r'\.when\(|[Hh]ata\b|\bFailure\b',
      ...extraError,
    ].join('|'),
  );
  final noLoading = <String>[];
  final noError = <String>[];
  var dataScreens = 0;
  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    final code = parsed.codeOnly;
    final src = parsed.raw;
    if (!screenFile.hasMatch(code) || !serverCall.hasMatch(src)) continue;
    dataScreens++;
    if (loadsOnOpen.hasMatch(code) && !loadingUi.hasMatch(src)) {
      noLoading.add(path);
    }
    if (!errorUi.hasMatch(src)) noError.add(path);
  }
  if (dataScreens == 0) return;
  _add(
    _sErrors,
    'Screens show a loading state while data loads',
    noLoading.isEmpty ? Level.pass : Level.warn,
    noLoading.isEmpty
        ? 'All $dataScreens screens that fetch data have a loading indicator.'
        : 'These screens fetch data when they open but have no loading indicator, so the user sees a blank or half-empty page: ${_list(noLoading)}',
    noLoading.isEmpty
        ? null
        : 'Show a progress indicator or skeleton until the first data arrives (ERROR-HANDLING.md, "Four states").',
  );
  _add(
    _sErrors,
    'Screens tell the user when the server call fails',
    noError.isEmpty ? Level.pass : Level.warn,
    noError.isEmpty
        ? 'All $dataScreens screens that call the server have an error message or retry.'
        : 'These screens call the server but show nothing when it fails (the page stays empty or the button seems to do nothing): ${_list(noError)}',
    noError.isEmpty
        ? null
        : 'Show a friendly message with "Try again"; never swallow the error silently.',
  );
}

// ------------------------------------------------ messages users can read

final _rawExceptionText = RegExp(
  r'\b(?:e|err|error|exception|ex|failure|\w+\.error)\.toString\(\)'
  r'|\$(?:e|err|error|exception|ex|stackTrace|stack|st)\b'
  r'|\$\{(?:e|err|error|exception|ex|snapshot|stackTrace|stack|st)\b[^}]*\}'
  r'|\.runtimeType\b',
);
final _statusOrPayload = RegExp(
  r'\bstatusCode\b|\bstatusMessage\b|\bresponse\??\.(?:data|body)\b',
);
final _serverText = RegExp(
  r'''\[\s*['"](?:message|error|detail|msg|errors|error_description)['"]\s*\]''',
);
final _developerWording = RegExp(
  r'\b[A-Z]\w+(?:Exception|Error)\b|\bException\b|\bHTTP \d{3}\b'
  r'|\b[Ee]rror \d{3}\b|\b[Hh]ata \d{3}\b|\bstatus ?code\b|\bdurum kodu\b'
  r'|\bstack ?trace\b|\bInternal Server Error\b|\bBad Request\b'
  r'|\bBad Gateway\b|\bUnauthorized\b|\berrno\b|\bnull pointer\b'
  r'|\bFailed to fetch\b|\bUnexpected token\b|\bXMLHttpRequest\b'
  r'|\bConnection refused\b|\bis not a subtype of\b|\([45]\d{2}\)',
);

void _checkUserFacingErrors() {
  final raw = <String>{};
  final status = <String>{};
  final server = <String>{};
  final wording = <String>{};
  final customUi = _semantics().customUiCalls;

  for (final MapEntry(key: path, value: parsed) in _parsedLib().entries) {
    final src = parsed.raw;
    bool shown(int offset) =>
        !parsed.isAllowed(offset) &&
        parsed.shownToUser(offset, customUiCalls: customUi);

    for (final m in _rawExceptionText.allMatches(src)) {
      if (!shown(m.start)) continue;
      final name = RegExp(r'^\$?\{?(e|ex|err)\b').firstMatch(m.group(0)!);
      if (name != null && !parsed.boundAsError(m.start, name.group(1)!)) {
        continue;
      }
      raw.add('$path:${parsed.lineOf(m.start)}');
    }
    for (final m in _statusOrPayload.allMatches(src)) {
      if (!shown(m.start)) continue;
      status.add('$path:${parsed.lineOf(m.start)}');
    }
    for (final m in _serverText.allMatches(src)) {
      if (!shown(m.start)) continue;
      final before = parsed.codeOnly.substring(
        (m.start - 60).clamp(0, m.start),
        m.start,
      );
      if (!RegExp(
        r'response|error|exception|\b(?:e|ex|err)\b[?!]?\.',
        caseSensitive: false,
      ).hasMatch(before)) {
        continue;
      }
      server.add('$path:${parsed.lineOf(m.start)}');
    }
    for (final span in parsed.stringLiterals) {
      if (!shown(span.start)) continue;
      final literal = src.substring(span.start, span.end);
      final hit = _developerWording.firstMatch(literal);
      if (hit != null) {
        wording.add('$path:${parsed.lineOf(span.start)} ("${hit.group(0)}")');
      }
    }
  }

  // Translation files are user-facing by definition.
  for (final dir in [
    'lib',
    'l10n',
    'assets',
    for (final pkg in workspacePackageDirs(_root)) '$pkg/lib',
  ]) {
    final d = Directory('$_root/$dir');
    if (!d.existsSync()) continue;
    for (final f in listTree(d, recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.arb')) continue;
      final rel = f.path.substring(_root.length + 1).replaceAll(r'\', '/');
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final value = RegExp(
          r'^\s*"[^@"][^"]*"\s*:\s*"(.*)"',
        ).firstMatch(lines[i])?.group(1);
        final hit = value == null ? null : _developerWording.firstMatch(value);
        if (hit != null) wording.add('$rel:${i + 1} ("${hit.group(0)}")');
      }
    }
  }

  _add(
    _sErrors,
    'No raw exception text shown to users',
    raw.isEmpty ? Level.pass : Level.fail,
    raw.isEmpty
        ? 'No exception objects, `e.toString()` or stack traces are put on screen.'
        : 'Exception text is shown to users (unreadable for them, and it can leak URLs and tokens): ${_list(raw.toList())}',
    raw.isEmpty
        ? null
        : 'Map the error to a typed failure and show a localized sentence that says what happened and what to do (ERROR-HANDLING.md, "Messages users can understand").',
  );
  _add(
    _sErrors,
    'No status codes or server responses shown to users',
    status.isEmpty ? Level.pass : Level.fail,
    status.isEmpty
        ? 'No HTTP status code or response body is put on screen.'
        : 'HTTP status code / response body shown to users: ${_list(status.toList())}',
    status.isEmpty
        ? null
        : 'Translate the status into a failure type (404 → "not found", 5xx → "something went wrong on our side") and show its localized message. Log the code instead.',
  );
  _add(
    _sErrors,
    'Server error text is not passed straight to users',
    server.isEmpty ? Level.pass : Level.warn,
    server.isEmpty
        ? 'No `data[\'message\']` style server text is put on screen.'
        : 'Text from the server response is shown as-is (often English, technical, or not in the user\'s language): ${_list(server.toList())}',
    server.isEmpty
        ? null
        : 'Show your own localized message chosen by an error code from the server. Server text is acceptable only for field validation the backend already localizes.',
  );
  _add(
    _sErrors,
    'Error wording is plain language',
    wording.isEmpty ? Level.pass : Level.warn,
    wording.isEmpty
        ? 'No developer wording (exception names, "HTTP 500", "status code") in user-facing strings.'
        : 'Developer wording in user-facing text: ${_list(wording.toList())}',
    wording.isEmpty
        ? null
        : 'Rewrite for a non-technical reader: what happened + what to do next ("Could not connect. Check your internet and try again.").',
  );
}
