import 'dart:async';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:biz_able_mobile/app/app_state.dart';
import 'package:biz_able_mobile/app/speech_input.dart';
import 'package:biz_able_mobile/features/assistant/speech_bridge.dart';
import 'package:biz_able_mobile/l10n/l10n.dart';
import 'package:biz_able_mobile/app/biz_able_app.dart';
import 'package:biz_able_mobile/app/biz_scaffold.dart';
import 'package:biz_able_mobile/app/floating_nav_bar.dart';
import 'package:biz_able_mobile/data/demo_business_repository.dart';
import 'package:biz_able_mobile/domain/business_metrics.dart';
import 'package:biz_able_mobile/domain/business_transaction.dart';
import 'package:biz_able_mobile/domain/product.dart';
import 'package:biz_able_mobile/domain/transaction_draft.dart';
import 'package:biz_able_mobile/app/biz_able_theme.dart';
import 'package:biz_able_mobile/app/main_shell.dart';
import 'package:biz_able_mobile/domain/invoice.dart';
import 'package:biz_able_mobile/features/assistant/demo_entry_interpreter.dart';
import 'package:biz_able_mobile/features/invoices/invoice_paper.dart';
import 'package:biz_able_mobile/features/purchases/buy_screen.dart';
import 'package:biz_able_mobile/features/settings/accessibility_screen.dart';
import 'package:biz_able_mobile/features/settings/voice_screen.dart';
import 'package:biz_able_mobile/features/invoices/invoices_screen.dart' show SellScreen;
import 'package:biz_able_mobile/features/invoices/form_tagger.dart';
import 'package:biz_able_mobile/features/invoices/voice_fill.dart';

void main() {
  // A fixed afternoon, so the seeded "today" records are all in the past.
  final now = DateTime(2026, 12, 14, 15);
  // BizAble's form model, as the app loads it at start-up.
  setUpAll(() => FormTagger.current = FormTagger.fromBytes(ByteData.sublistView(File('assets/nlu/form_tagger.bin').readAsBytesSync())));

  Future<AppState> pumpApp(
    WidgetTester tester,
    Size size, {
    bool onboarded = true,
    SpeechInput? speechInput,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    // The phone's voice: says anything at once, and tells the app it is done.
    const voice = MethodChannel('bizable/speech');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(voice, (call) async {
      if (call.method == 'speak' || call.method == 'play') {
        scheduleMicrotask(() => messenger.handlePlatformMessage(
              voice.name,
              voice.codec.encodeMethodCall(const MethodCall('done')),
              (_) {},
            ));
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(voice, null));
    final appState = AppState(
      repository: DemoBusinessRepository(now: now),
      onboarded: onboarded,
      clock: () => now,
      speechInput: speechInput,
    );
    await tester.pumpWidget(BizAbleApp(appState: appState));
    await tester.pumpAndSettle();
    return appState;
  }

  Finder navLabel(String label) => find.descendant(
    of: find.byType(FloatingNavBar),
    matching: find.text(label),
  );

  // flutter_test's byTooltip looks for the framework Tooltip type, not the
  // material_ui one this app uses, so match the message directly.
  Finder navTooltip(String label) => find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == label,
  );

  testWidgets('Onboarding leads to the dashboard as a guest', (tester) async {
    await pumpApp(tester, const Size(390, 844), onboarded: false);

    Future<void> tapText(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    expect(find.text('English'), findsWidgets);
    await tapText('Continue');
    expect(find.text('Simplified'), findsWidgets);
    await tapText('Continue');
    await tapText('Continue as guest');

    expect(find.text('Quick actions'), findsOneWidget);
  });

  testWidgets('First setup matches the phone and says so; Simplified stays the person\'s choice', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('bizable/accessibility'),
      (call) async => {'screenReader': false, 'highContrast': true, 'reduceMotion': true},
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('bizable/accessibility'),
          null,
        ));
    final appState = await pumpApp(tester, const Size(390, 844), onboarded: false);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(appState.highContrast, isTrue);
    expect(appState.reduceMotion, isTrue);
    expect(appState.voice, isFalse);
    expect(appState.simple, isFalse);

    await tester.ensureVisible(find.text('Continue'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(
      find.text("Turned on to match your phone's settings: High Contrast and Reduced motion."),
      findsOneWidget,
    );
  });

  testWidgets('Nepali text is marked Nepali for TalkBack, and setup offers the Nepali voice', (tester) async {
    var voiceStatus = 'download';
    var opened = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('bizable/accessibility'),
      (call) async => switch (call.method) {
        'nepaliVoice' => {'status': voiceStatus, 'engine': 'Speech Services by Google', 'googleInstalled': true},
        'getNepaliVoice' => () {
            opened++;
            return 'install';
          }(),
        _ => null,
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('bizable/accessibility'),
          null,
        ));
    final handle = tester.ensureSemantics();
    final appState = await pumpApp(tester, const Size(390, 844), onboarded: false);

    Locale? localeOf(String label) =>
        tester.getSemantics(find.bySemanticsLabel(RegExp(label)).first).getSemanticsData().locale;
    expect(localeOf('Choose language'), const Locale('en'));
    expect(find.text('Add the Nepali voice'), findsNothing);

    await tester.tap(find.text('नेपाली'));
    await tester.pumpAndSettle();
    expect(appState.language, AppLanguage.nepali);
    expect(localeOf(tr('Choose language')), const Locale('ne', 'NP'));

    final add = find.text(tr('Download the Nepali voice'));
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(opened, 1);

    // Back from the download: it checks again and says the voice is ready.
    voiceStatus = 'ready';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text(tr('The Nepali voice is ready')), findsOneWidget);
    handle.dispose();
  });

  testWidgets('Speaking several items: heard words shown, each item checked, recorded on a tap', (tester) async {
    final speech = SpeechInput(backend: _FakeSpeech('दुई वटा बटुवा र एउटा झोला बेचें', then: ['हो']));
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: speech);
    await speech.prepare();
    expect(speech.ready, isTrue);
    appState.setLanguage(AppLanguage.nepali);
    appState.selectTab(MainTab.assistant);
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel(tr('Speak to the assistant')));
    await tester.pumpAndSettle();
    expect(find.text(tr('Listening in {language}…', {'language': 'नेपाली'})), findsOneWidget);
    await tester.tap(find.text(tr('Done')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // The owner sees what they said; the assistant reads the converted sentence.
    expect(find.text('दुई वटा बटुवा र एउटा झोला बेचें'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    // A guest has no invoices: the sale is recorded here, with buttons. Nothing more is
    // asked by voice in the Assistant.
    expect(find.text(tr('Record {count} items', {'count': '2'})), findsOneWidget);
    expect(find.text(tr('Listening in {language}…', {'language': 'नेपाली'})), findsNothing);
    await tester.ensureVisible(find.text(tr('Record {count} items', {'count': '2'})));
    await tester.tap(find.text(tr('Record {count} items', {'count': '2'})));
    await tester.pumpAndSettle();
    expect(find.text(tr('{count} records saved.', {'count': '2'})), findsOneWidget);
    expect(appState.transactions.where((t) => t.productId == 'coin-purse' && t.quantity == 2), isNotEmpty);
    appState.setLanguage(AppLanguage.english);
  });

  testWidgets('Sell fills itself by voice, one field at a time', (tester) async {
    final speech = SpeechInput(
      backend: _FakeSpeech('दुई वटा बटुवा इसेवाबाट बेचें', then: [
        // The item, its quantity and eSewa came in the first answer: not asked again.
        '६०० रुपैयाँ', // price of one
        'छैन', // anything else
        'हरि गुरुङ', // name
        '९८४१२३४५६७', // mobile number
        '५ प्रतिशत छुट', // discount
        'पर्दैन', // note: skipped
        // Read back: the price changed by naming it with the new one, then stopped.
        'बटुवाको दर ६५०',
        'stop',
      ]),
    );
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: speech);
    await speech.prepare();
    tester.state<NavigatorState>(find.byType(Navigator).first).push(
      MaterialPageRoute<void>(builder: (_) => SellScreen(appState: appState)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(tr('Fill by voice')));
    await _answerAll(tester, 12);
    // The conversation stays on screen, each question and answer, until it is hidden.
    expect(find.text(tr('Conversation')), findsOneWidget);
    // "stop" at the read back: cancelled, nothing saved, the form kept.
    expect(find.text(tr('Okay, cancelled. Nothing was saved; what is filled in stays on screen.')), findsOneWidget);
    await tester.tap(find.text(tr('Hide')));
    await tester.pumpAndSettle();
    final fields = tester.widgetList<EditableText>(find.byType(EditableText)).map((e) => e.controller.text);
    expect(fields, containsAll(['2', '650', 'हरि गुरुङ', '9841234567']));
    expect(find.widgetWithText(TextFormField, 'हरि गुरुङ'), findsOneWidget);
    expect(find.text(tr('The customer gets the invoice on their phone, with an eSewa pay link.')), findsOneWidget);
    expect(find.text(tr('Fill by voice')), findsOneWidget);
    // The 5% discount, further down the form.
    await tester.scrollUntilVisible(find.text(tr('Discount % (optional)')), 300,
        scrollable: find.descendant(of: find.byType(SellScreen), matching: find.byType(Scrollable)).first);
    await tester.pumpAndSettle();
    expect(tester.widgetList<EditableText>(find.byType(EditableText)).map((e) => e.controller.text), contains('5'));
  });

  testWidgets('Sell on credit by voice: the name is needed, the number can be skipped', (tester) async {
    final speech = SpeechInput(
      backend: _FakeSpeech('दुई वटा बटुवा उधारोमा बेचें', then: ['हो', 'छैन', 'हरि गुरुङ', 'पर्दैन', 'पर्दैन', 'पर्दैन', 'stop']),
    );
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: speech);
    await speech.prepare();
    tester.state<NavigatorState>(find.byType(Navigator).first).push(
      MaterialPageRoute<void>(builder: (_) => SellScreen(appState: appState)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(tr('Fill by voice')));
    await _answerAll(tester, 10);
    await tester.tap(find.text(tr('Hide')));
    await tester.pumpAndSettle();
    final fields = tester.widgetList<EditableText>(find.byType(EditableText)).map((e) => e.controller.text).toList();
    expect(fields, containsAll(['2', '550', 'हरि गुरुङ']));
    expect(fields, isNot(contains('9841234567')));
    expect(find.text(tr('Paid later. It goes in Who owes you, and you can send a reminder with a pay link.')), findsOneWidget);
    await tester.scrollUntilVisible(find.text(tr('Mobile number (optional)')), 200,
        scrollable: find.descendant(of: find.byType(SellScreen), matching: find.byType(Scrollable)).first);
    expect(find.text(tr('Mobile number (optional)')), findsOneWidget);
  });

  testWidgets('Swiping changes the page and the bar follows', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    expect(appState.tab, MainTab.transactions);

    // Choosing in the bar moves the pages too.
    await tester.tap(navTooltip('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Accessibility & display'), findsOneWidget);
  });

  testWidgets('Simplified is black and white with fewer words', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    expect(find.byType(ColorFiltered), findsNothing);
    appState.setSimple(true);
    await tester.pumpAndSettle();
    expect(find.byType(ColorFiltered), findsOneWidget);
    expect(find.textContaining('than this time last month'), findsNothing);
  });

  /// Records what the phone is asked to say, and tells the app each is said.
  List<String> recordSpeech(WidgetTester tester) {
    final said = <String>[];
    const voice = MethodChannel('bizable/speech');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(voice, (call) async {
      if (call.method == 'speak' || call.method == 'play') {
        if (call.arguments case {'text': final String text}) said.add(text);
        scheduleMicrotask(() => messenger.handlePlatformMessage(
              voice.name,
              voice.codec.encodeMethodCall(const MethodCall('done')),
              (_) {},
            ));
      }
      return null;
    });
    return said;
  }

  /// Simplified's big round mic (a demo where the phone can't turn speech into text).
  Finder bigMic() => find.bySemanticsLabel(RegExp(r'^(Speak to the assistant|Open voice input demo)$'));

  testWidgets('Simplified is one page: four boxes, the conversation, a big mic and no bar', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    final said = recordSpeech(tester);
    appState.setSimple(true);
    await tester.pumpAndSettle();

    expect(find.byType(FloatingNavBar), findsNothing);
    expect(find.byType(PageView), findsNothing);
    for (final box in ['Overview', 'Sales & Purchases', 'Inventory', 'Profile']) {
      expect(find.text(box), findsOneWidget, reason: box);
    }
    // The conversation is started, and said aloud though Voice Assisted is off.
    final greeting = tr('Namaste {name}! Tap the big button below and tell me what you sold or bought.',
        {'name': appState.business.firstName});
    expect(find.text(greeting), findsOneWidget);
    expect(said, [greeting]);
    // The big button sits in the middle, below the conversation.
    final mic = tester.getRect(bigMic());
    expect(mic.width, greaterThanOrEqualTo(80));
    expect(mic.center.dx, closeTo(195, 1));
    expect(mic.top, greaterThan(tester.getRect(find.text(greeting)).bottom));
    // Today's sales are on the Overview box: the only number on the page.
    expect(find.text('रु 9,800'), findsOneWidget);
    expect(find.textContaining('रु'), findsOneWidget);

    // Back to Standard and back again: greeted once each time the app opens.
    appState.setSimple(false);
    await tester.pumpAndSettle();
    expect(find.byType(FloatingNavBar), findsOneWidget);
    appState.setSimple(true);
    await tester.pumpAndSettle();
    expect(said, hasLength(1));
  });

  testWidgets('Simplified: each box opens its page, and back returns to the conversation', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    appState.setSimple(true);
    await tester.pumpAndSettle();

    Future<void> back() async {
      await tester.tap(find.bySemanticsLabel(tr('Go back')).last);
      await tester.pumpAndSettle();
      expect(bigMic(), findsOneWidget);
    }

    await tester.tap(find.text('Sales & Purchases'));
    await tester.pumpAndSettle();
    expect(find.text(tr('Search sales and purchases')), findsOneWidget);
    await back();

    await tester.tap(find.text('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Accessibility & display'), findsOneWidget);
    await back();

    // Overview has the numbers, none folded away, and its "View all" opens Inventory.
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    expect(find.text('Today’s sales'), findsOneWidget);
    expect(find.text('3 sales'), findsOneWidget);
    await tester.ensureVisible(find.text('View all'));
    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(find.text(tr('Search products')), findsOneWidget);
    await back();
    // Only Inventory was open: one back and the conversation is there.
    expect(find.text('Today’s sales'), findsNothing);

    // And again: "View all" still opens it the second time.
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('View all'));
    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(find.text(tr('Search products')), findsOneWidget);
    await back();
  });

  testWidgets('Simplified: the big button listens, and the answer is said aloud', (tester) async {
    final speech = SpeechInput(backend: _FakeSpeech('दुई वटा बटुवा र एउटा झोला बेचें'));
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: speech);
    await speech.prepare();
    appState.setLanguage(AppLanguage.nepali);
    appState.setSimple(true);
    await tester.pumpAndSettle();
    final said = recordSpeech(tester);

    await tester.tap(find.bySemanticsLabel(tr('Speak to the assistant')));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(tr('Done speaking')), findsOneWidget);
    expect(find.bySemanticsLabel(tr('Stop listening')), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(tr('Done speaking')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text(tr('Record {count} items', {'count': '2'})), findsOneWidget);
    expect(appState.voice, isFalse);
    expect(said, isNotEmpty);

    // Typing is there too, beside the big button.
    await tester.tap(find.bySemanticsLabel(tr('Type instead')));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    appState.setLanguage(AppLanguage.english);
  });

  testWidgets('Profile: Accessibility and Voice & speech open different pages', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    await tester.tap(navTooltip('Profile'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Accessibility & display'));
    await tester.pumpAndSettle();
    expect(find.byType(AccessibilityScreen), findsOneWidget);
    await tester.drag(find.byType(ListView).last, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('Speech rate'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Go back').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Voice & speech'));
    await tester.tap(find.text('Voice & speech'));
    await tester.pumpAndSettle();
    expect(find.text('How BizAble speaks and listens'), findsOneWidget);
    expect(find.text('Speech rate'), findsOneWidget);
    expect(find.byType(VoiceScreen), findsOneWidget);
    expect(find.byType(AccessibilityScreen), findsNothing);
    // The speed chosen here shows on the Profile row.
    await tester.tap(find.text('Normal'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Slow').last);
    await tester.pumpAndSettle();
    expect(appState.speechRate, 0.75);
    await tester.tap(find.bySemanticsLabel('Go back').last);
    await tester.pumpAndSettle();
    expect(find.text('Slow'), findsOneWidget);
  });

  testWidgets('Home shows today from the sample business', (tester) async {
    await pumpApp(tester, const Size(390, 844));

    expect(find.text('Guest mode · Sample business'), findsOneWidget);
    // 5 × 800 + 2 × 1,800 + 4 × 550
    expect(find.text('रु 9,800'), findsOneWidget);
    expect(find.text('3 sales'), findsOneWidget);
  });

  testWidgets('Phone width shows an icon-only navbar', (tester) async {
    await pumpApp(tester, const Size(390, 844));

    expect(navLabel('Sales & Purchases'), findsNothing);
    expect(navTooltip('Sales & Purchases'), findsOneWidget);

    await tester.tap(navTooltip('Profile'));
    await tester.pumpAndSettle();
    expect(find.text('Accessibility & display'), findsOneWidget);
  });

  testWidgets('The assistant sits in the middle of the navbar, larger', (
    tester,
  ) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    final order = [
      'Home',
      'Sales & Purchases',
      'Assistant',
      'Inventory',
      'Profile',
    ];
    final xs = [
      for (final label in order) tester.getCenter(navTooltip(label)).dx,
    ];
    expect(xs, [...xs]..sort());
    final bar = tester.getRect(find.byType(FloatingNavBar));
    expect(xs[2], closeTo(bar.center.dx, 1));

    await tester.tap(navTooltip('Assistant'));
    await tester.pumpAndSettle();
    expect(appState.tab, MainTab.assistant);
    // Screen readers still hear each item as a selectable button.
    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.bySemanticsLabel('Assistant').last),
      matchesSemantics(
        label: 'Assistant',
        isButton: true,
        hasSelectedState: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('Home is calm: one way to sell, no extra boxes', (tester) async {
    await pumpApp(tester, const Size(390, 844));

    expect(find.text('BIZABLE AI ASSISTANT'), findsNothing);
    expect(find.text('First month of records'), findsNothing);
    expect(find.text('Add cost prices for a true figure'), findsNothing);
    expect(find.text('Cash sale bill'), findsNothing);
    expect(find.text('New invoice'), findsNothing);

    // A guest has no invoices: Sell records a plain sale, with no switch to a purchase.
    await tester.ensureVisible(find.text('Sell'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();
    expect(find.text('Add a sale'), findsOneWidget);
    expect(find.text('Record type'), findsNothing);
  });

  testWidgets('The shop and the bell stay put while Home scrolls', (
    tester,
  ) async {
    await pumpApp(tester, const Size(390, 844));
    final bell = find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('Notifications'),
    );
    final before = tester.getRect(bell.first);
    await tester.drag(find.byType(ListView).first, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.getRect(bell.first), before);
  });

  testWidgets('Every button a screen reader finds can be pressed', (
    tester,
  ) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    final handle = tester.ensureSemantics();
    for (final tab in MainShell.order) {
      appState.selectTab(tab);
      await tester.pumpAndSettle();
      final silent = <String>[];
      void visit(SemanticsNode node) {
        final data = node.getSemanticsData();
        final flags = data.flagsCollection;
        final disabled = flags.isEnabled == Tristate.isFalse;
        if (flags.isButton &&
            !disabled &&
            !data.hasAction(SemanticsAction.tap)) {
          silent.add(data.label);
        }
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(
        tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
      );
      expect(silent, isEmpty, reason: '$tab');
    }
    handle.dispose();
  });

  test('Amounts are written out as a bill writes them', () {
    expect(numberInWords(0), 'zero');
    expect(numberInWords(15), 'fifteen');
    expect(numberInWords(4500), 'four thousand five hundred');
    expect(numberInWords(125000), 'one lakh twenty-five thousand');
    expect(numberInWords(30000000), 'three crore');
    expect(numberInWords(1203047), 'twelve lakh three thousand forty-seven');
    expect(amountInWords(450050), 'Rupees four thousand five hundred and fifty paisa only');
  });

  testWidgets('An invoice reads like a printed bill', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final invoice = Invoice.fromJson({
      'id': 'i1',
      'number': 'INV-0002',
      'status': 'unpaid',
      'customer': {'id': 'c1', 'name': 'Hari Gurung', 'phone': '+9779841234567'},
      'lines': [
        {
          'id': 'l1',
          'description': 'Pashmina shawl',
          'quantity': '2',
          'unit': 'pcs',
          'ratePaisa': 225000,
          'lineTotalPaisa': 450000,
        },
      ],
      'subtotalPaisa': 450000,
      'discountPaisa': 50000,
      'totalPaisa': 400000,
      'discount': {'type': 'amount', 'valuePaisa': 50000},
      'createdAt': '2026-12-14T09:00:00Z',
      'issuedAt': '2026-12-14T09:00:00Z',
    });
    for (final scale in [1.0, 2.0]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: BizAbleTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 844),
              textScaler: TextScaler.linear(scale),
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: InvoicePaper(
                  invoice: invoice,
                  shopName: 'Sarita Fancy Store',
                  shopLocation: 'Bhaktapur',
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull, reason: 'text at $scale×');
    }
    expect(find.text('INVOICE'), findsOneWidget);
    expect(find.text('INV-0002'), findsOneWidget);
    expect(find.text('रु 4,000'), findsOneWidget);
    expect(find.text('UNPAID'), findsOneWidget);
    expect(find.text('For: Sarita Fancy Store'), findsOneWidget);
    expect(
      find.textContaining('Rupees four thousand only', findRichText: true),
      findsOneWidget,
    );
    final handle = tester.ensureSemantics();
    expect(
      find.bySemanticsLabel(
        'Invoice INV-0002 for Hari Gurung, total रु 4,000, unpaid.',
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel('1. Pashmina shawl, 2 pcs at रु 2,250, रु 4,500.'),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('Wide screens show navbar labels', (tester) async {
    await pumpApp(tester, const Size(900, 1000));

    expect(navLabel('Sales & Purchases'), findsOneWidget);
    expect(navLabel('Assistant'), findsOneWidget);
  });

  testWidgets('Assistant asks which product, with the choices in view', (
    tester,
  ) async {
    final appState = await pumpApp(tester, const Size(375, 812));
    final before = appState.transactions.length;

    await tester.tap(navTooltip('Assistant'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'sold 2 caps');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    // The buttons must be on screen above the message box, not scrolled out of view.
    final choice = find.text('Woven coin purse');
    expect(choice, findsOneWidget);
    final box = tester.getRect(find.byType(TextField));
    expect(tester.getRect(choice).bottom, lessThanOrEqualTo(box.top));

    await tester.tap(choice);
    await tester.pumpAndSettle();
    expect(find.text('SALE PREVIEW'), findsOneWidget);
    await tester.ensureVisible(find.text('Confirm'));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(appState.transactions.length, before + 1);
    expect(appState.transactions.first.productId, 'coin-purse');
  });

  testWidgets('A purchase said to the Assistant opens Buy stock, which talks it through', (tester) async {
    final speech = SpeechInput(
      backend: _FakeSpeech('२० वटा बटुवा ३००० मा किनें', then: ['छैन', 'नगद', 'बटुवाको दर १६०', 'हो']),
    );
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: speech);
    await speech.prepare();
    // Voice Assisted is off: Buy stock is a conversation all the same.
    expect(appState.voice, isFalse);
    final stock = appState.productById('coin-purse')!.stock;
    await tester.tap(navTooltip('Assistant'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(tr('Speak to the assistant')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('Done')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(BuyScreen), findsOneWidget);
    expect(find.text(tr('Conversation')), findsOneWidget);
    var saw = false;
    for (var i = 0; i < 10 && find.byType(BuyScreen).evaluate().isNotEmpty; i++) {
      final done = find.text(tr('Done'));
      if (done.evaluate().isNotEmpty) {
        saw |= find.textContaining('Say yes to save').evaluate().isNotEmpty;
        await tester.tap(done.last);
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }
    expect(saw, isTrue);
    // 3,000 for 20 was the total (150 each); changed at the read back to 160 each; saved on
    // yes; the stock went up 20.
    final bought = appState.transactions.firstWhere((t) => t.productId == 'coin-purse' && t.type != TransactionType.sale);
    expect((bought.amount, bought.quantity, bought.category), (3200, 20, 'Stock purchase'));
    expect(appState.productById('coin-purse')!.stock, stock + 20);
    expect(find.byType(BuyScreen), findsNothing);
  });

  testWidgets('Buy stock asks the cost of each item, and finds items none are left of', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: SpeechInput(
      backend: _FakeSpeech('५ वटा बटुवा किनें', then: ['जम्मा १००० पर्‍यो', 'छैन', 'नगद', 'हो']),
    ));
    await appState.speechInput.prepare();
    final purse = appState.productById('coin-purse')!;
    // None left: still a product to buy.
    await appState.saveProduct(purse.copyWith(stock: 0));
    tester.state<NavigatorState>(find.byType(Navigator).first).push(
      MaterialPageRoute<void>(builder: (_) => BuyScreen(appState: appState)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('Fill by voice')));
    await _answerAll(tester, 8, until: find.byType(BuyScreen));
    final bought = appState.transactions.firstWhere((t) => t.productId == 'coin-purse' && t.type != TransactionType.sale);
    expect((bought.amount, bought.quantity, bought.unitPrice), (1000, 5, 200));
    expect(appState.productById('coin-purse')!.stock, 5);
  });

  testWidgets('The Assistant composer takes the whole width', (tester) async {
    await pumpApp(tester, const Size(390, 844));
    await tester.tap(navTooltip('Assistant'));
    await tester.pumpAndSettle();
    final send = tester.getRect(find.bySemanticsLabel(RegExp('Send message')).last);
    final field = tester.getRect(find.byType(TextField));
    // The mic at the left edge, send at the right, the field between: no gap kept for a
    // floating button.
    expect(field.left, lessThan(90));
    expect(send.right, greaterThan(390 - 30));
    expect(field.width, greaterThan(200));
  });

  testWidgets('A voice form can be paused and resumed with large buttons', (tester) async {
    final speech = SpeechInput(backend: _FakeSpeech('दुई वटा बटुवा बेचें'));
    final appState = await pumpApp(tester, const Size(390, 844), speechInput: speech);
    await speech.prepare();
    tester.state<NavigatorState>(find.byType(Navigator).first).push(
      MaterialPageRoute<void>(builder: (_) => SellScreen(appState: appState)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('Fill by voice')));
    await tester.pumpAndSettle();
    expect(find.text(tr('Done')), findsOneWidget);
    expect(tester.getSize(find.ancestor(of: find.text(tr('Done')), matching: find.byType(InkWell)).first).height,
        greaterThanOrEqualTo(56));
    await tester.tap(find.text(tr('Pause')));
    await tester.pumpAndSettle();
    expect(find.text(tr('Paused. Nothing is heard until you resume.')), findsOneWidget);
    expect(find.text(tr('Done')), findsNothing);
    await tester.tap(find.text(tr('Resume')));
    await tester.pumpAndSettle();
    // Listening again, from where it was: the first answer fills the items.
    expect(find.text(tr('Done')), findsOneWidget);
    await tester.tap(find.text(tr('Done')));
    await tester.pumpAndSettle();
    // It goes on to the next field: the price of the purse.
    expect(find.textContaining(tr('Price of one {name}, in rupees?', {'name': 'Woven coin purse'})), findsWidgets);
    await tester.tap(find.text(tr('Stop')));
    await tester.pumpAndSettle();
    expect(find.text(tr('Fill by voice')), findsOneWidget);
  });

  testWidgets('Assistant records a typed sale within stock', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    final before = appState.transactions.length;

    await tester.tap(navTooltip('Assistant'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'Sold 3 dhaka tote bags for 800 each',
    );
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('SALE PREVIEW'), findsOneWidget);
    expect(find.text('रु 2,400'), findsOneWidget);

    await tester.ensureVisible(find.text('Confirm'));
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();

    expect(find.text('SALE RECORDED'), findsOneWidget);
    expect(appState.transactions.length, before + 1);
    expect(appState.productById('dhaka-tote')!.stock, 0);
  });

  for (final textSize in [100, 150]) {
    testWidgets('Every screen lays out at phone width, $textSize% text', (
      tester,
    ) async {
      final appState = await pumpApp(tester, const Size(390, 844));
      appState.changeTextSize(textSize - 100);
      appState.setHighContrast(textSize > 100);
      await tester.pumpAndSettle();

      for (final tab in MainShell.order) {
        appState.selectTab(tab);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$tab');
      }

      final context = tester.element(find.byType(FloatingNavBar));
      for (final open in [openInsights, openAccessibility]) {
        open(context, appState);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        Navigator.of(context).pop();
        await tester.pumpAndSettle();
      }
    });
  }

  testWidgets('A new product with only a cost sells at cost + 25%', (tester) async {
    final appState = await pumpApp(tester, const Size(390, 844));
    appState.selectTab(MainTab.inventory);
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('Add')).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, tr('Product name')), 'Thermos');
    await tester.enterText(find.widgetWithText(TextFormField, tr('Cost price')), '410');
    await tester.pumpAndSettle();
    // Shown before saving: रु 410 + 25% = रु 512.50, so रु 513.
    expect(find.text('513'), findsOneWidget);
    expect(find.text(tr('Cost + 25%')), findsOneWidget);
    await tester.ensureVisible(find.text(tr('Save product')));
    await tester.tap(find.text(tr('Save product')));
    await tester.pumpAndSettle();
    final thermos = appState.products.firstWhere((p) => p.name == 'Thermos');
    expect((thermos.price, thermos.costPrice), (513, 410));
  });

  test('Listening ends when the owner stops, measured against the room', () async {
    Future<bool> endsWithin(List<double> sound) async {
      final input = SpeechInput(backend: _Loudness(sound));
      await input.prepare();
      expect(await input.start(), isTrue);
      var ended = false;
      unawaited(input.quiet().then((_) => ended = true));
      await Future<void>.delayed(Duration(milliseconds: sound.length * 50 + 200));
      await input.cancel();
      return ended;
    }

    List<double> of(double db, int ms) => List.filled(ms ~/ 50, db);
    // A quiet room: speech, then a short pause mid-price, then more speech: still listening.
    expect(await endsWithin([...of(-60, 300), ...of(-30, 800), ...of(-58, 900), ...of(-30, 500)]), isFalse);
    // Then quiet for longer: it ends.
    expect(await endsWithin([...of(-60, 300), ...of(-30, 800), ...of(-58, 1800)]), isTrue);
    // A noisy shop (-35 dB around): the noise alone is not taken as speech or as quiet...
    expect(await endsWithin(of(-35, 2500)), isFalse);
    // ...and speech over it, then back to the noise, ends it.
    expect(await endsWithin([...of(-35, 400), ...of(-18, 800), ...of(-35, 1800)]), isTrue);
    // Speech getting softer (between speech and the room) is not taken as the end.
    expect(await endsWithin([...of(-60, 300), ...of(-30, 600), ...of(-46, 2000)]), isFalse);
  });

  group('Sale from speech', () {
    final repo = DemoBusinessRepository(now: now);
    final reader = SaleFromSpeech(products: repo.products, metrics: BusinessMetrics(repo.transactions, now: now));
    Heard said(String words) => Heard(words, toBizAbleCommand(words));

    test('BizAble’s own model reads each field, without the rules', () {
      FormSaid model(String words, [String? asked]) => reader.readByModel(FormTagger.current!, said(words), asked: asked);
      String items(FormSaid f) =>
          [for (final i in f.items) '${i.productId}|${i.quantity}|${i.unit}|${i.rate}${i.rateIsTotal ? ' total' : ''}${i.remove ? '|off' : ''}'].join(', ');
      // Items, with quantity, rate (each or in total) and how it was paid.
      var f = model('दुई वटा बटुवा इसेवाबाट बेचें');
      expect((items(f), f.paidBy), ('coin-purse|2|pcs|null', PaidBy.esewa));
      f = model('तीन वटा झोला एउटाको ८०० रुपैयाँ नगदमा');
      expect((items(f), f.paidBy), ('dhaka-tote|3|pcs|800', PaidBy.cash));
      f = model('sold 2 coin purses at 600 each by e-sewa, 5 percent discount');
      expect((items(f), f.paidBy, f.discountPercent), ('coin-purse|2|null|600', PaidBy.esewa, 5));
      expect(items(model('दुई वटा बटुवा र एउटा झोला')), 'coin-purse|2|pcs|null, dhaka-tote|1|null|null');
      expect(items(model('jhola 2 wata jamma 1600')), 'dhaka-tote|2|pcs|1600 total');
      // A change, to a named item or the one being talked about; an item taken off.
      const change = 'What should I change? Say the item and the new quantity or rate, the discount, or the payment.';
      expect(items(model('बटुवाको दर ६०० बनाउ', change)), 'coin-purse|null|null|600');
      expect(items(model('दर छ सय', change)), 'null|null|null|600');
      expect(items(model('तीन वटा बनाउनुहोस्', change)), 'null|3|pcs|null');
      expect(items(model('झोला हटाउनुहोस्', change)), 'dhaka-tote|null|null|null|off');
      // Discounts, payment, name and number, yes and no.
      expect(model('५० रुपे छुट दिनुस्', change).discountRupees, 50);
      expect(model('५ प्रतिशत छुट', change).discountPercent, 5);
      expect(model('ई-सेवा', tr('Is it paid in cash, by eSewa, or on credit?')).paidBy, PaidBy.esewa);
      expect(model('ई सेवा बाट').paidBy, PaidBy.esewa);
      expect(model('नगद', tr('Is it paid in cash, by eSewa, or on credit?')).paidBy, PaidBy.cash);
      expect(model('हरि गुरुङ', tr('What is the customer’s name?')).name, 'हरि गुरुङ');
      expect(model('९८४१२३४५६७', tr('What is the customer’s mobile number?')).phone, '9841234567');
      f = model('ग्राहक सीता शर्मा ९८०१२३४५६७', change);
      expect((f.name, f.phone), ('सीता शर्मा', '9801234567'));
      const readBack = '2 Woven coin purse, 550 rupees each. Say yes to save, or say what to change.';
      expect(model('होइन', readBack).answer, isFalse);
      expect(model('हो', readBack).answer, isTrue);
      // What a first sentence is for.
      expect(model('बटुवा कति बाँकी छ').intent, SpokenIntent.stock);
      expect(model('आज कति बिक्री भयो').intent, SpokenIntent.question);
      expect(model('दुई वटा बटुवा बेचें').intent, SpokenIntent.sell);
      expect(model('बिजुली बिल ५०० तिरें').intent, SpokenIntent.expense);
      // Credit (उधारो): rupees with no goods, goods on credit, money paid back, who owes, reminders.
      f = model('हरिलाई ५०० उधारो');
      expect((f.intent, f.paidBy, f.name, f.amount), (SpokenIntent.sell, PaidBy.credit, 'हरि', 500));
      f = model('दुई वटा बटुवा उधारोमा बेचें');
      expect((f.intent, f.paidBy, items(f)), (SpokenIntent.sell, PaidBy.credit, 'coin-purse|2|pcs|null'));
      expect(model('उधारो', tr('Is it paid in cash, by eSewa, or on credit?')).paidBy, PaidBy.credit);
      f = model('सीताले ३०० तिरिन्');
      expect((f.intent, f.name, f.amount), (SpokenIntent.collect, 'सीता', 300));
      f = model('Hari paid 500 by esewa');
      expect((f.intent, f.name, f.amount, f.paidBy), (SpokenIntent.collect, 'Hari', 500, PaidBy.esewa));
      expect(model('कसले कति तिर्न बाँकी छ').intent, SpokenIntent.owing);
      f = model('हरिको उधारो कति छ');
      expect((f.intent, f.name), (SpokenIntent.owing, 'हरि'));
      f = model('हरिलाई सम्झाउनुहोस्');
      expect((f.intent, f.name), (SpokenIntent.remind, 'हरि'));
      expect(model('३००', tr('How much did {name} pay?', {'name': 'Hari'})).amount, 300);
      // Buying and ordering stock.
      f = model('२० वटा बटुवा ३००० मा किनें');
      expect((f.intent, items(f)), (SpokenIntent.buy, 'coin-purse|20|pcs|3000 total'));
      f = model('बटुवा २० वटा मगाउनुहोस्');
      expect((f.intent, items(f)), (SpokenIntent.order, 'coin-purse|20|pcs|null'));
    });

    test('any field from any answer, in Nepali or English', () {
      FormSaid read(String words, [String? asked]) => reader.read(said(words), asked: asked);
      // Discounts: percent, or rupees.
      expect(read('५० प्रतिशत छुट').discountPercent, 50);
      expect(read('5 percent discount').discountPercent, 5);
      expect(read('५०% छुट').discountPercent, 50);
      expect(read('छुट ५० रुपैयाँ').discountRupees, 50);
      expect(read('५ रुपे छुट दिनुस्').discountRupees, 5);
      // A new rate for a product, or for the item being talked about; a new quantity.
      final rate = read('बटुवाको दर ६०० बनाउ').items.single;
      expect((rate.productId, rate.rate, rate.quantity), ('coin-purse', 600, null));
      final bare = read('दर छ सय').items.single;
      expect((bare.productId, bare.rate), (null, 600));
      final qty = read('तीन वटा बनाउनुहोस्').items.single;
      expect((qty.productId, qty.quantity), (null, 3));
      // Taken off.
      final off = read('झोला हटाउनुहोस्').items.single;
      expect((off.productId, off.remove), ('dhaka-tote', true));
      // Cash or e-Sewa, however written; a name said in passing; a number; yes and no.
      expect(read('ई-सेवा').paidBy, PaidBy.esewa);
      expect(read('इसेवा बाट तिर्यो').paidBy, PaidBy.esewa);
      expect(read('नगद').paidBy, PaidBy.cash);
      expect(read('ग्राहक हरि गुरुङ').name, 'हरि गुरुङ');
      expect(read('हरि गुरुङ', tr('What is the customer’s name?')).name, 'हरि गुरुङ');
      final number = read('९८४१२३४५६७', tr('What is the customer’s mobile number?'));
      expect((number.phone, number.items.length, number.choice), ('9841234567', 0, null));
      expect(read('होइन').answer, isFalse);
      expect(read('हो').answer, isTrue);
      expect(read('होइन').choice, isNull);
      // All at once.
      final all = read('दुई वटा बटुवा दर ६०० ई-सेवाबाट, ५ प्रतिशत छुट, ग्राहक हरि गुरुङ ९८४१२३४५६७');
      expect((all.items.single.quantity, all.items.single.rate), (2, 600));
      expect((all.paidBy, all.discountPercent, all.phone), (PaidBy.esewa, 5, '9841234567'));
    });

    test('several items, each checked, with the payment', () {
      final got = reader.items(said('दुई वटा बटुवा र एउटा झोला इसेवाबाट बेचें'));
      expect([for (final l in got.lines) '${l.productId}×${l.quantity}'], ['coin-purse×2', 'dhaka-tote×1']);
      expect(got.paidBy, PaidBy.esewa);
      expect(got.problems, isEmpty);

      final over = reader.items(said('sold 5 dhaka tote and 1 coin purse'));
      expect([for (final l in over.lines) l.productId], ['coin-purse']);
      expect(over.problems.single, contains('Dhaka tote bag'));

      // Not a product's name: the owner is asked which product it was, never guessed.
      final unknown = reader.items(said('sold 2 umbrellas'));
      expect(unknown.lines, isEmpty);
      expect(unknown.choice, isNotNull);
    });

    test('a phone number however it is said', () {
      expect(reader.phone(said('९८४१२३४५६७')), '9841234567');
      expect(reader.phone(said('98 41 23 45 67')), '9841234567');
      expect(reader.phone(said('+977 9812345678')), '9812345678');
      expect(reader.phone(said('1234')), isNull);
    });

    test('a name, cash or eSewa, and yes or no', () {
      expect(reader.name(said('his name is hari gurung')), 'Hari Gurung');
      expect(reader.name(said('हरि गुरुङ हो')), 'हरि गुरुङ');
      expect(reader.name(said('98412')), isNull);
      expect(reader.paidBy(said('नगद')), PaidBy.cash);
      expect(reader.paidBy(said('by esewa')), PaidBy.esewa);
      expect(reader.paidBy(said('हरि')), isNull);
      expect(SaleFromSpeech.yesNo(said('हो')), isTrue);
      expect(SaleFromSpeech.yesNo(said('होइन')), isFalse);
      expect(SaleFromSpeech.yesNo(said('yes save it')), isTrue);
      expect(SaleFromSpeech.yesNo(said('no')), isFalse);
      expect(SaleFromSpeech.yesNo(said('हरि')), isNull);
    });
  });

  group('Assistant', () {
    final repo = DemoBusinessRepository(now: now);
    final brain = AssistantBrain(
      products: repo.products,
      metrics: BusinessMetrics(repo.transactions, now: now),
    );

    test('Nepali prices, however they are said', () {
      TransactionDraft spoken(String words) =>
          (brain.respond('sold ${toBizAbleCommand(words)}') as DraftReply).draft;
      // A number after the product is its price, with or without "मा" / "रुपैयाँ".
      expect(spoken('एक झोला नौ सय').unitPrice, 900);
      expect(spoken('एउटा झोला आठ सय पचास रुपैयाँमा बेचें').unitPrice, 850);
      expect(spoken('एउटा झोला ८,५०० मा बेचें').unitPrice, 8500);
      expect(spoken('एउटा झोला डेढ हजारमा बेचें').unitPrice, 1500);
      // "प्रति गोटा" and "दरले" are each; "जम्मा" is the total.
      expect(spoken('दुई वटा बटुवा, प्रति गोटा ६०० रुपैयाँ बेचें').amount, 1200);
      expect(spoken('दुईवटा बटुवा पाँच सय पचासका दरले बेचें').amount, 1100);
      expect(spoken('दुई वटा बटुवा जम्मा बाह्र सय मा बेचें').unitPrice, 600);
      // Otherwise the reading nearer the usual price (रु 550): 600 is each, 1000 is for both.
      expect(spoken('दुई वटा बटुवा ६०० रुपैयाँमा बेचेँ').unitPrice, 600);
      expect(spoken('दुई वटा बटुवा एक हजार मा बेचें').unitPrice, 500);
    });

    String text(String message) => (brain.respond(message) as TextReply).text;
    TransactionDraft draft(String message) =>
        (brain.respond(message) as DraftReply).draft;

    test('understands romanized Nepali', () {
      final d = draft('Aaja 2 ota jhola 800 rupaiya ko dar le beche.');
      expect(d.productId, 'dhaka-tote');
      expect(d.quantity, 2);
      expect(d.amount, 1600);
    });

    test('uses the selling price when none is said', () {
      final d = draft('sold 2 coin purses by esewa');
      expect(d.productId, 'coin-purse');
      expect(d.amount, 1100);
      expect(d.paymentMethod, 'eSewa');
    });

    test('a total price is split per item', () {
      expect(draft('sold 2 laptop sleeves for 3400').unitPrice, 1700);
    });

    test('will not sell more than is in stock', () {
      expect(text('sold 5 dhaka tote bags'), contains('only have 3'));
      expect(draft('sold 3 dhaka tote bags').quantity, 3);
    });

    test('asks which product when the name is not in the inventory', () {
      final ask = brain.respond('sold 2 noodles') as ChoiceReply;
      expect(ask.text, contains('“noodles”'));
      expect(ask.choices, hasLength(4));
      final d = (brain.respond(
        ask.message,
        product: ask.choices.firstWhere((p) => p.id == 'coin-purse'),
      ) as DraftReply).draft;
      expect(d.productId, 'coin-purse');
      expect(d.quantity, 2);
    });

    test('finds a product by a typo or without its spaces', () {
      expect(draft('sold 1 lokta jornal').productId, 'lokta-journal');
      expect(draft('sold 1 dhakatote').productId, 'dhaka-tote');
    });

    test('asks which one when two products fit', () {
      final two = AssistantBrain(
        products: [
          for (final (id, name) in [
            ('basmati', 'Basmati Rice'),
            ('jeera', 'Jeera Masino Rice'),
          ])
            Product(
              id: id,
              name: name,
              price: 100,
              stock: 20,
              visual: ProductVisual.bag,
              unit: 'kg',
            ),
        ],
        metrics: BusinessMetrics(const [], now: now),
      );
      final ask = two.respond('sold 2 kg chamal') as ChoiceReply;
      expect(ask.choices.map((p) => p.id), ['basmati', 'jeera']);
      expect(
        (two.respond('sold 2 kg basmati') as DraftReply).draft.productId,
        'basmati',
      );
      expect(
        (two.respond('how much rice do i have') as TextReply).text,
        allOf(contains('Basmati'), contains('Jeera')),
      );
    });

    test('a purchase of a product adds it to stock', () {
      final d = draft('bought 10 lokta journals for 4000');
      expect(d.type, TransactionType.expense);
      expect(d.productId, 'lokta-journal');
      expect(d.unitPrice, 400);
      expect(d.category, 'Stock purchase');
    });

    test('an expense needs no product', () {
      final d = draft('spent 500 on transport');
      expect(d.productId, isNull);
      expect(d.amount, 500);
      expect(d.category, 'Transport');
    });

    ItemsReply items(String message) => brain.respond(message) as ItemsReply;

    test('several items in one sentence are each checked', () {
      final r = items('sold 2 coin purses and 1 dhaka tote by esewa');
      expect(r.drafts.map((d) => d.productId), ['coin-purse', 'dhaka-tote']);
      expect(r.drafts.map((d) => d.amount), [1100, 800]);
      expect(r.drafts.every((d) => d.paymentMethod == 'eSewa'), isTrue);
      expect(r.problems, isEmpty);
    });

    test('items that can\'t be sold are listed with the reason, the rest kept', () {
      final r = items('sold 2 coin purses, 5 dhaka totes and 1 soap');
      expect(r.drafts.single.productId, 'coin-purse');
      expect(r.problems.map((p) => p.problem), [
        'Only 3 of Dhaka tote bag in stock.',
        '“soap” is not in your inventory.',
      ]);
      // Two mentions of one product together can't go over its stock.
      expect(items('sold 2 dhaka totes and 2 dhaka totes').problems.single.problem, contains('Only 1'));
      expect(items('sold 2 coin purses and bought 3 journals').problems.single.problem, contains('separately'));
    });

    test('a total said for several items is checked against their prices', () {
      final r = items('sold 1 coin purse and 1 dhaka tote for 500');
      expect(r.drafts.map((d) => d.amount), [550, 800]);
      expect(r.note, contains('add up to'));
      expect(items('sold 1 coin purse for 500 and 1 dhaka tote for 800').drafts.map((d) => d.amount), [500, 800]);
    });

    test('several expenses and purchases in one sentence', () {
      expect(items('spent 500 on transport and 200 on tea').drafts.map((d) => (d.category, d.amount)),
          [('Transport', 500), ('Other expenses', 200)]);
      final bought = items('bought 10 lokta journals for 4000 and 5 coin purses for 1500').drafts;
      expect(bought.map((d) => (d.productId, d.unitPrice)), [('lokta-journal', 400), ('coin-purse', 300)]);
    });

    test('spoken Nepali with several items, through the speech bridge', () {
      final r = items(toBizAbleCommand('दुई वटा बटुवा र एउटा झोला इसेवाबाट बेचें'));
      expect(r.drafts.map((d) => (d.productId, d.quantity, d.paymentMethod)),
          [('coin-purse', 2, 'eSewa'), ('dhaka-tote', 1, 'eSewa')]);
      final paid = items(toBizAbleCommand('भाडा पन्ध्र हजार र बिजुली पाँच सय तिरें')).drafts;
      expect(paid.map((d) => (d.category, d.amount)), [('Rent', 15000), ('Bills', 500)]);
    });

    test('says what it can\'t do instead of guessing', () {
      expect(text("delete yesterday's sale"), contains('can’t delete'));
      expect(text('change the price of coin purse to 600'), contains('can’t change'));
      expect(text('send a reminder to Hari'), contains('can’t send'));
      expect(text('sold 2 coin purses on credit'), contains('on credit'));
      expect(text('what is the weather'), startsWith('I can’t help with that.'));
      // A question about sales is answered, not recorded as a sale.
      expect(text('how much did I sell today'), startsWith('Today you sold'));
    });

    test('answers stock questions', () {
      expect(
        text('how many lokta journals do I have'),
        startsWith('You have 2 of Lokta paper journal.'),
      );
      expect(text('check stock'), contains('Felt laptop sleeve: 18'));
      expect(text('what is running low'), contains('Dhaka tote bag'));
    });
  });
}

/// Speech to text without a phone: set up at once, and "hears" [words], then each of [then]
/// in turn (the answers to the app's questions).
/// A microphone that reports [sound] as its loudness, a reading every 50 ms.
class _Loudness extends _FakeSpeech {
  _Loudness(this.sound) : super('');
  final List<double> sound;

  @override
  Stream<double> levels() => Stream.periodic(const Duration(milliseconds: 50), (i) => i).take(sound.length).map((i) => sound[i]);
}

/// Taps Done for each question of a voice conversation, up to [most] times, while [until]
/// (if given) is on screen.
Future<void> _answerAll(WidgetTester tester, int most, {Finder? until}) async {
  for (var i = 0; i < most; i++) {
    await tester.pumpAndSettle();
    if (until != null && until.evaluate().isEmpty) break;
    final done = find.text(tr('Done'));
    if (done.evaluate().isEmpty) break;
    await tester.tap(done.last);
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

class _FakeSpeech implements SpeechBackend {
  _FakeSpeech(this.words, {List<String> then = const []}) : _then = [...then];
  final String words;
  final List<String> _then;
  bool _first = true;
  bool _installed = false;

  @override
  bool get supported => true;

  @override
  Future<bool> installed() async => _installed;

  @override
  Future<void> install(void Function(double progress) progress) async {
    progress(1);
    _installed = true;
  }

  @override
  Future<bool> startRecording() async => true;

  @override
  Future<String?> stopRecording() async => 'fake.wav';

  @override
  Future<void> cancelRecording() async {}

  @override
  Stream<double> levels() => const Stream.empty();

  @override
  Future<Uint8List?> read(String path) async => null;

  @override
  Future<void> discard(String path) async {}

  @override
  Future<String?> keepAudio(Uint8List audio) async => null;

  @override
  Future<String> recognize(String path, String language, {bool detect = false}) async {
    if (_first) {
      _first = false;
      return words;
    }
    return _then.isEmpty ? '' : _then.removeAt(0);
  }
}
