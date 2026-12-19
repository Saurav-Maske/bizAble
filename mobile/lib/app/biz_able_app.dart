import 'package:material_ui/material_ui.dart';

import '../features/onboarding/onboarding_screen.dart';
import 'app_state.dart';
import 'biz_able_theme.dart';
import 'main_shell.dart';
import 'simple_shell.dart';
import '../ui/widgets.dart';
import '../l10n/l10n.dart';

class BizAbleApp extends StatefulWidget {
  const BizAbleApp({super.key, required this.appState});

  final AppState appState;

  @override
  State<BizAbleApp> createState() => _BizAbleAppState();
}

class _BizAbleAppState extends State<BizAbleApp> {
  AppState get appState => widget.appState;
  late String _locale = _key;

  String get _key => '${appState.language.code}-${appState.bikramSambat}';

  @override
  void initState() {
    super.initState();
    appState.addListener(_localeChanged);
  }

  @override
  void dispose() {
    appState.removeListener(_localeChanged);
    super.dispose();
  }

  /// Text and dates are read when screens build, so a new language or
  /// calendar rebuilds every screen, keeping where the owner is.
  void _localeChanged() {
    if (_key == _locale) return;
    _locale = _key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      void rebuild(Element e) {
        e.markNeedsBuild();
        e.visitChildren(rebuild);
      }

      if (mounted) (context as Element).visitChildren(rebuild);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) => MaterialApp(
        title: tr('BizAble'),
        debugShowCheckedModeBanner: false,
        theme: BizAbleTheme.light(highContrast: appState.highContrast, simple: appState.simple),
        builder: (context, child) {
          final media = MediaQuery.of(context);
          final systemScale = media.textScaler.scale(1);
          return MediaQuery(
            data: media.copyWith(
              textScaler: TextScaler.linear(systemScale * appState.textScale),
              disableAnimations:
                  media.disableAnimations || appState.reduceMotion,
            ),
            // Simplified shows everything in black and white: colour stops competing
            // for attention. Meaning never rests on colour alone (signs, words, icons).
            // Tells TalkBack which language the words are in, so it reads Nepali with
            // the phone's Nepali voice instead of spelling it out in English.
            child: Semantics(
              localeForSubtree: appState.language == AppLanguage.nepali ? _nepali : _english,
              child: appState.simple
                  ? ColorFiltered(colorFilter: _greyscale, child: child ?? const SizedBox.shrink())
                  : child ?? const SizedBox.shrink(),
            ),
          );
        },
        home: switch (appState.status) {
          AppStatus.starting => _Launch(waking: appState.serverWaking),
          AppStatus.failed => _Launch(error: appState.startError, onRetry: appState.start),
          AppStatus.ready when appState.onboarded =>
            appState.simple ? SimpleShell(appState: appState) : MainShell(appState: appState),
          AppStatus.ready => OnboardingScreen(appState: appState),
        },
      ),
    );
  }
}

/// While a saved sign-in is checked, or when the server could not be reached.
class _Launch extends StatelessWidget {
  const _Launch({this.error, this.onRetry, this.waking = false});

  final String? error;

  /// The server is slow to answer: it is probably starting up.
  final bool waking;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const LogoMark(size: 64),
                const SizedBox(height: 20),
                if (error == null) ...[
                  Semantics(
                    label: tr('Opening BizAble'),
                    child: CircularProgressIndicator(color: p.teal),
                  ),
                  if (waking) ...[
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        tr('Waking up the server… The first time after a quiet spell this can take up to a minute.'),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.muted, fontSize: BizType.body),
                      ),
                    ),
                  ],
                ] else ...[
                  Text(
                    error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.text, fontSize: BizType.body),
                  ),
                  const SizedBox(height: 16),
                  BizButton(label: tr('Try again'), onPressed: onRetry),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Luminance-preserving black and white (Rec. 709 weights).
const _nepali = Locale('ne', 'NP');
const _english = Locale('en');

const _greyscale = ColorFilter.matrix(<double>[
  0.2126, 0.7152, 0.0722, 0, 0,
  0.2126, 0.7152, 0.0722, 0, 0,
  0.2126, 0.7152, 0.0722, 0, 0,
  0, 0, 0, 1, 0,
]);
