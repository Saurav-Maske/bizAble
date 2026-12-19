import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;

import '../data/api/api_client.dart';
import '../data/api/auth_service.dart';
import '../data/api/backend.dart';
import '../data/api/speech_api.dart';
import '../data/business_repository.dart';
import '../domain/business_metrics.dart';
import '../domain/business_profile.dart';
import '../domain/business_transaction.dart';
import '../domain/invoice.dart';
import '../domain/product.dart';
import '../domain/transaction_draft.dart';
import 'phone_settings.dart';
import 'speech.dart';
import 'speech_input.dart';
import '../l10n/l10n.dart';

enum AppLanguage {
  english('English', 'Continue in English', 'en'),
  nepali('नेपाली', 'नेपालीमा जारी राख्नुहोस्', 'ne');

  const AppLanguage(this.label, this.hint, this.code);

  final String label;
  final String hint;
  final String code;
}

/// The design's accessibility presets. Contrast, voice and simplified can
/// be combined; Standard resets them and the text size.
enum Preset {
  standard('Standard', 'Reset presets and text size'),
  contrast('High Contrast', 'Stronger colors, borders, and focus cues'),
  voice('Voice Assisted', 'Read screen summaries and assistant replies aloud'),
  simple('Simplified', 'Focus on essential tasks; expand details as needed');

  const Preset(this._title, this._description);

  final String _title;
  final String _description;

  String get title => tr(_title);
  String get description => tr(_description);
}

enum MainTab { home, transactions, inventory, assistant, profile }

/// [AppStatus.starting] while a saved sign-in is checked at launch;
/// [AppStatus.failed] when the server could not be reached then.
enum AppStatus { starting, ready, failed }

class AppState extends ChangeNotifier {
  /// Without [backend] the app runs on [repository] alone (the demo data).
  AppState({
    BusinessRepository? repository,
    this.backend,
    SpeechController? speech,
    SpeechInput? speechInput,
    this._onboarded = false,
    DateTime Function()? clock,
  }) : assert(repository != null || backend != null),
       repository = repository ?? backend!.repository,
       speech = speech ?? SpeechController(),
       speechInput = speechInput ?? SpeechInput(),
       _clock = clock ?? DateTime.now,
       _status = backend == null ? AppStatus.ready : AppStatus.starting {
    backend?.api.onSignedOut = _signedOutByServer;
    backend?.api.slow.addListener(notifyListeners);
    _syncLocale();
    // ElevenLabs through the BizAble server; the offline demo has only the phone's models.
    final b = backend;
    if (b != null && b.demo == null) {
      this.speechInput
        ..online = ServerSpeech(b.api)
        ..allowOnline = (() => _onlineVoice && _user != null && !_needsBusiness && !_offline)
        ..words = () => [for (final p in products) p.name];
    }
  }

  final BusinessRepository repository;
  final Backend? backend;
  final SpeechController speech;

  /// Speech to text for the Assistant's mic, on the phone (see SpeechInput).
  final SpeechInput speechInput;
  final DateTime Function() _clock;

  bool _onboarded;
  AppStatus _status;
  String? _startError;
  SignedInUser? _user;
  bool _needsBusiness = false;
  bool _busy = false;
  int _unread = 0;
  Timer? _prefsTimer;
  Timer? _syncTimer;
  bool _offline = false;
  DateTime? _offlineCopyTime;
  AppLanguage _language = AppLanguage.english;
  MainTab _tab = MainTab.home;

  bool _highContrast = false;
  bool _voice = false;
  bool _simple = false;
  bool _reduceMotion = false;
  int _textSize = 100;
  double _speechRate = 1.0;

  static const minTextSize = 100;
  static const maxTextSize = 150;

  // ---- Navigation & onboarding ----

  bool get onboarded => _onboarded;
  AppLanguage get language => _language;

  /// Dates and months in Bikram Sambat (the default) or the Gregorian calendar.
  bool get bikramSambat => _bikramSambat;
  bool _bikramSambat = true;

  void setBikramSambat(bool value) {
    if (value == _bikramSambat) return;
    _bikramSambat = value;
    _syncLocale();
    notifyListeners();
    _savePreferences();
  }

  /// What `tr` and `Fmt` read.
  void _syncLocale() {
    L.nepali = _language == AppLanguage.nepali;
    L.bs = _bikramSambat;
  }
  MainTab get tab => _tab;

  void completeOnboarding() {
    _onboarded = true;
    _tab = MainTab.home;
    notifyListeners();
    _savePreferences();
  }

  void setLanguage(AppLanguage language) {
    if (language == _language) return;
    _language = language;
    _syncLocale();
    notifyListeners();
    _savePreferences();
  }

  void selectTab(MainTab tab) {
    if (tab == _tab) return;
    speech.stop();
    _tab = tab;
    notifyListeners();
  }

  /// Simplified: a box's page was closed, so the conversation is in front again. Nothing
  /// to redraw; the next "View all" then counts as a change.
  void backToConversation() => _tab = MainTab.home;

  /// Simplified greets the owner aloud once each time the app opens.
  bool greeted = false;

  // ---- Accessibility preferences ----

  bool get highContrast => _highContrast;
  bool get voice => _voice;
  bool get simple => _simple;
  bool get reduceMotion => _reduceMotion;
  int get textSize => _textSize;
  double get textScale => _textSize / 100;
  double get speechRate => _speechRate;

  /// The design switches grids to one column above 110% text.
  bool get largeText => _textSize > 110;

  bool isPresetSelected(Preset preset) => switch (preset) {
    Preset.standard =>
      !_highContrast && !_voice && !_simple && _textSize == minTextSize,
    Preset.contrast => _highContrast,
    Preset.voice => _voice,
    Preset.simple => _simple,
  };

  void selectPreset(Preset preset) {
    switch (preset) {
      case Preset.standard:
        speech.stop();
        _highContrast = false;
        _voice = false;
        _simple = false;
        _textSize = minTextSize;
      case Preset.contrast:
        _highContrast = !_highContrast;
      case Preset.voice:
        if (_voice) speech.stop();
        _voice = !_voice;
      case Preset.simple:
        _simple = !_simple;
    }
    notifyListeners();
    _savePreferences();
  }

  void setHighContrast(bool value) => _set(() => _highContrast = value);
  void setVoice(bool value) {
    if (!value) speech.stop();
    _set(() => _voice = value);
  }

  void setSimple(bool value) => _set(() => _simple = value);
  void setReduceMotion(bool value) => _set(() => _reduceMotion = value);

  /// Turns on what the phone's own settings ask for (never turns anything off), and
  /// returns the names of what it turned on, for the setup screen to say. Simplified
  /// is the person's own choice: no phone setting means it.
  List<String> applyPhoneSettings(PhoneSettings phone) {
    final turnedOn = <String>[];
    _set(() {
      if (phone.screenReader && !_voice) {
        _voice = true;
        turnedOn.add(Preset.voice.title);
      }
      if (phone.highContrast && !_highContrast) {
        _highContrast = true;
        turnedOn.add(Preset.contrast.title);
      }
      if (phone.reduceMotion && !_reduceMotion) {
        _reduceMotion = true;
        turnedOn.add(tr('Reduced motion'));
      }
    });
    return turnedOn;
  }

  void changeTextSize(int delta) => _set(
    () => _textSize = (_textSize + delta).clamp(minTextSize, maxTextSize),
  );

  void setSpeechRate(double rate) => _set(() => _speechRate = rate);

  /// ElevenLabs hears the owner and asks the questions, when the BizAble server has it.
  /// On by default, which setup says; off keeps every recording on the phone.
  bool get onlineVoice => _onlineVoice;
  bool _onlineVoice = true;

  /// This build can use online voice at all (not the offline demo).
  bool get onlineVoiceOffered => speechInput.online != null;

  void setOnlineVoice(bool value) => _set(() => _onlineVoice = value);

  /// "High Contrast + Simplified", "Standard" or "Custom text size".
  String get presetSummary {
    final names = [
      for (final p in [Preset.contrast, Preset.voice, Preset.simple])
        if (isPresetSelected(p)) p.title,
    ];
    if (names.isNotEmpty) return names.join(' + ');
    return _textSize == minTextSize ? tr('Standard') : tr('Custom text size');
  }

  void _set(VoidCallback change) {
    change();
    notifyListeners();
    _savePreferences();
  }

  Map<String, dynamic> get _preferences => {
    'language': _language.code,
    'highContrast': _highContrast,
    'voiceAssisted': _voice,
    'simplified': _simple,
    'reducedMotion': _reduceMotion,
    'textSize': _textSize,
    'speechRate': _speechRate,
    'onboardingCompleted': _onboarded,
    'calendar': _bikramSambat ? 'bs' : 'ad',
    'onlineVoice': _onlineVoice,
  };

  void _applyPreferences(Map<String, dynamic> p) {
    _language = p['language'] == 'ne' ? AppLanguage.nepali : AppLanguage.english;
    _highContrast = p['highContrast'] as bool? ?? false;
    _voice = p['voiceAssisted'] as bool? ?? false;
    _simple = p['simplified'] as bool? ?? false;
    _reduceMotion = p['reducedMotion'] as bool? ?? false;
    _textSize = ((p['textSize'] as num?)?.toInt() ?? minTextSize).clamp(minTextSize, maxTextSize);
    _speechRate = (p['speechRate'] as num?)?.toDouble() ?? 1.0;
    _bikramSambat = p['calendar'] != 'ad';
    _onlineVoice = p['onlineVoice'] as bool? ?? true;
    _syncLocale();
  }

  /// Saved to the account a moment after the last change.
  void _savePreferences() {
    final b = backend;
    if (b == null || _user == null || _needsBusiness) return;
    _prefsTimer?.cancel();
    _prefsTimer = Timer(const Duration(milliseconds: 800), () {
      b.savePreferences(_preferences).catchError((Object e) => debugPrint('Preferences not saved: $e'));
    });
  }

  void speak(String text) =>
      speech.speak(text, rate: _speechRate, language: _language.code);

  /// Says [text] to the owner and waits until it has been said, before the app listens
  /// for the answer: in the ElevenLabs voice when online voice is on, else in the phone's
  /// voice. With TalkBack on, TalkBack says it instead (a second voice would talk over it),
  /// and this waits about as long as that takes. Only for owners who chose Voice Assisted:
  /// for everyone else (TalkBack users too) the words are on screen and nothing is said.
  /// True if something was said.
  ///
  /// [always]: said even without Voice Assisted. Only for a conversation the owner started
  /// themselves (filling Sell or a purchase by voice), where the questions are the point.
  Future<bool> talk(String text, {bool always = false}) async {
    await speech.stop();
    // Only for owners who chose Voice Assisted: not through TalkBack either.
    if (!_voice && !always) return false;
    final screenReader =
        WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.accessibleNavigation;
    if (screenReader) {
      await announceToScreenReader(text, language: _language.code);
      final ms = (900 + text.length * (_language == AppLanguage.nepali ? 95 : 70) / _speechRate).round();
      await Future<void>.delayed(Duration(milliseconds: ms.clamp(1200, 15000)));
      return true;
    }
    final file = await speechInput.voiceFile(text);
    if (file == null || !await speech.playAndWait(file)) {
      await speech.speakAndWait(text, rate: _speechRate, language: _language.code);
    }
    return true;
  }

  // ---- Account ----

  AppStatus get status => _status;
  String? get startError => _startError;

  /// Null without a backend, or before sign-in.
  SignedInUser? get user => _user;
  bool get isGuest => _user?.isGuest ?? true;

  /// True with a backend; false for the built-in demo data.
  bool get connected => backend != null;

  /// Signed in, but the business has not been set up yet.
  bool get needsBusiness => _needsBusiness;

  /// A sign-in or setup request is running.
  bool get busy => _busy;

  /// Invoices and bills need a Google account.
  bool get canInvoice => connected && !isGuest;

  int get unreadNotifications => _unread;

  /// A request is taking long: the server may be waking up.
  bool get serverWaking => backend?.api.slow.value ?? false;

  /// The server could not be reached: the app shows what it had and keeps
  /// new sales on the phone.
  bool get offline => _offline;

  /// When the data shown offline was loaded, if the app started without signal.
  DateTime? get offlineCopyTime => _offlineCopyTime;

  /// Sales and purchases waiting on the phone, newest first.
  List<BusinessTransaction> get pendingRecords => backend?.repository.pending ?? const [];

  int get needsAttentionCount => backend?.repository.needsAttentionCount ?? 0;

  /// At launch: picks up the saved sign-in, if there is one. Without signal,
  /// opens on the copy saved last time.
  Future<void> start() async {
    final b = backend;
    if (b == null) return;
    _status = AppStatus.starting;
    _startError = null;
    notifyListeners();
    try {
      final user = await b.auth.restore();
      if (user != null) {
        _user = user;
        b.repository.user = user;
        _applyPreferences(await b.preferences());
        await _afterSignIn(fromOnboarding: false);
      }
      _status = AppStatus.ready;
    } on ApiException catch (e) {
      final saved = e.isNetwork && b.api.tokens.refreshToken != null ? await b.repository.loadSnapshot() : null;
      if (saved != null) {
        _user = saved;
        _onboarded = true;
        _needsBusiness = false;
        _tab = MainTab.home;
        _offlineCopyTime = await b.repository.snapshotTime();
        _goOffline();
        _status = AppStatus.ready;
      } else {
        _status = AppStatus.failed;
        _startError = e.message;
      }
    } catch (e) {
      // Anything else (the phone's storage, a plugin): the screen to try again, never a
      // spinner that doesn't end.
      debugPrint('Start failed: $e');
      _status = AppStatus.failed;
      _startError = tr('BizAble couldn’t open your account. Try again.');
    }
    notifyListeners();
  }

  void _goOffline() {
    _offline = true;
    _syncTimer ??= Timer.periodic(const Duration(seconds: 30), (_) => trySync());
  }

  /// Send what waits on the phone and reload. Quietly stays offline when the
  /// server still cannot be reached.
  Future<void> trySync() async {
    final b = backend;
    if (b == null || _user == null) return;
    try {
      await b.repository.refresh();
      _offline = false;
      _offlineCopyTime = null;
      if (b.repository.pendingCount == b.repository.needsAttentionCount) {
        _syncTimer?.cancel();
        _syncTimer = null;
      }
      unawaited(refreshNotifications());
    } on ApiException catch (e) {
      if (e.isNetwork) _goOffline();
    }
    notifyListeners();
  }

  /// Send a record the server refused again, once the owner has fixed the
  /// cause.
  Future<void> retryPending(BusinessTransaction t) async {
    await backend!.repository.retryPending(t.pending!.key);
    await refreshProducts();
  }

  Future<void> discardPending(BusinessTransaction t) async {
    await backend!.repository.discardPending(t.pending!.key);
    notifyListeners();
  }

  Future<void> signInWithGoogle() => _signIn(() => backend!.auth.signInWithGoogle());

  /// With a backend, a guest account that sets up its own shop next; without,
  /// the in-memory demo.
  Future<void> continueAsGuest() async {
    if (backend == null) return completeOnboarding();
    await _signIn(() => backend!.auth.continueAsGuest(), guest: true);
  }

  Future<void> devSignIn(String email, String name) =>
      _signIn(() => backend!.auth.devSignIn(email, name));

  /// A guest keeps their data and signs in with Google from now on.
  Future<void> upgradeGuest() => _run(() async {
    _user = await backend!.auth.upgradeGuest();
    backend!.repository.user = _user;
    unawaited(_startPush());
  });

  Future<void> _signIn(Future<SignedInUser> Function() signIn, {bool guest = false}) => _run(() async {
    _user = await signIn();
    await _afterSignIn(fromOnboarding: true);
  });

  Future<void> _afterSignIn({required bool fromOnboarding}) async {
    final b = backend!;
    b.repository.user = _user;
    if (await b.repository.loadBusiness() == null) {
      _needsBusiness = true;
      return;
    }
    await b.repository.refresh();
    _offline = false;
    if (b.repository.pendingCount > b.repository.needsAttentionCount) _goOffline();
    // Both at once, so onboarding never shows the sign-in step again.
    _needsBusiness = false;
    _onboarded = true;
    _tab = MainTab.home;
    if (fromOnboarding) _savePreferences();
    unawaited(speechInput.checkOnline());
    unawaited(_startPush());
    unawaited(refreshNotifications());
  }

  /// The setup step after a first Google sign-in.
  Future<void> createBusiness({required String name, required String ownerName, required String location}) =>
      _run(() async {
        await backend!.repository.createBusiness(name: name, ownerName: ownerName, location: location);
        await _afterSignIn(fromOnboarding: true);
      });

  Future<void> updateBusiness({String? name, String? ownerName, String? location}) => _run(
    () => backend!.repository.updateBusiness(name: name, ownerName: ownerName, location: location),
  );

  Future<void> signOut() async {
    final b = backend;
    if (b == null) return;
    speech.stop();
    _prefsTimer?.cancel();
    await b.push.stop();
    await b.auth.signOut();
    _clearSession();
  }

  void _signedOutByServer() => _clearSession();

  void _clearSession() {
    unawaited(backend?.repository.clear());
    _syncTimer?.cancel();
    _syncTimer = null;
    _offline = false;
    _offlineCopyTime = null;
    _user = null;
    _needsBusiness = false;
    _onboarded = false;
    _unread = 0;
    _tab = MainTab.home;
    notifyListeners();
  }

  /// Runs [work] with [busy] set; errors go to the caller.
  Future<void> _run(Future<void> Function() work) async {
    _busy = true;
    notifyListeners();
    try {
      await work();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _startPush() async {
    final b = backend;
    if (b == null || isGuest) return;
    await b.push.start(onMessage: (_) {
      refresh();
      refreshNotifications();
    });
  }

  /// Reload the business data (pull to refresh, after a payment). Sends
  /// what is waiting on the phone first.
  Future<void> refresh() async {
    try {
      await repository.refresh();
      if (_offline) {
        _offline = false;
        _offlineCopyTime = null;
      }
    } on ApiException catch (e) {
      if (e.isNetwork && connected) _goOffline();
      notifyListeners();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> refreshNotifications() async {
    final b = backend;
    if (b == null || _user == null) return;
    try {
      _unread = (await b.invoices.notifications()).unread;
      notifyListeners();
    } on ApiException catch (e) {
      debugPrint('Notifications not loaded: $e');
    }
  }

  void markNotificationsSeen() {
    _unread = 0;
    notifyListeners();
  }

  // ---- Business data ----

  DateTime get now => _clock();
  BusinessProfile get business => repository.business;
  List<BusinessTransaction> get transactions => repository.transactions;
  List<Product> get products => repository.products;
  Outstanding get outstanding => repository.outstanding;
  List<Product> get lowStockProducts =>
      products.where((p) => p.isLowStock).toList();

  BusinessMetrics get metrics => BusinessMetrics(transactions, now: now);

  Product? productById(String? id) =>
      id == null ? null : products.where((p) => p.id == id).firstOrNull;

  /// Saves a confirmed draft and, for product sales, takes the items out
  /// of stock. Throws [ApiException] when the server refuses it.
  Future<BusinessTransaction> recordDraft(TransactionDraft draft) async {
    final transaction = await repository.recordDraft(draft, now);
    if (transaction.isPending) _goOffline();
    notifyListeners();
    return transaction;
  }

  /// A cash payment: the server's answer, or null when there was no signal
  /// and it was kept on the phone to send later.
  Future<Map<String, dynamic>?> payOrKeep(
    String path,
    Map<String, dynamic> body, {
    required String description,
    required int amountPaisa,
    required bool moneyIn,
  }) async {
    final b = backend;
    if (b == null) throw StateError('Payments need the server.');
    final data = await b.repository.payOrKeep(
      path,
      body,
      description: description,
      amountPaisa: amountPaisa,
      moneyIn: moneyIn,
      now: now,
    );
    if (data == null) _goOffline();
    notifyListeners();
    return data;
  }

  /// Deletes a typed-in record and moves its stock back.
  Future<void> deleteTransaction(BusinessTransaction transaction) async {
    await repository.deleteTransaction(transaction);
    notifyListeners();
  }

  /// Reload the products after something changed them elsewhere.
  Future<void> refreshProducts() async {
    await backend?.repository.refreshProducts();
    notifyListeners();
  }

  /// Adds a product, or saves changes to one already in the list.
  Future<Product> saveProduct(Product product) async {
    final saved = await repository.saveProduct(product, isNew: productById(product.id) == null);
    notifyListeners();
    return saved;
  }

  bool _disposed = false;

  /// Requests still running when the state goes away finish quietly.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    backend?.api.slow.removeListener(notifyListeners);
    _prefsTimer?.cancel();
    _syncTimer?.cancel();
    speech.dispose();
    super.dispose();
  }
}
