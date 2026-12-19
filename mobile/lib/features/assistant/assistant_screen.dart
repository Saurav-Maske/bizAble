import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollDirection;

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/app_state.dart';
import '../../app/biz_able_theme.dart';
import '../../app/biz_scaffold.dart';
import '../../app/format.dart';
import '../../app/phone_settings.dart';
import '../../app/speech_input.dart';
import '../../data/api/shop_api.dart' show CustomerBalance;
import '../../domain/business_transaction.dart';
import '../../domain/invoice.dart';
import '../../domain/product.dart';
import '../../domain/transaction_draft.dart';
import '../../ui/feedback.dart';
import '../../ui/payment_amount.dart';
import '../../ui/biz_icon.dart';
import '../../ui/transaction_form_sheet.dart';
import '../../ui/widgets.dart';
import '../invoices/invoices_screen.dart' show InvoiceDetailScreen, openSell;
import '../invoices/form_tagger.dart' show FormTagger;
import '../invoices/voice_fill.dart' show FormSaid, PaidBy, SaleFromSpeech, SpokenIntent;
import '../../data/api/api_client.dart' show ApiException;
import '../../data/api/shop_api.dart' show InsightReport;
import '../insights/advice_view.dart';
import '../insights/insights_screen.dart';
import '../orders/order_sheet.dart' show openOrder;
import '../purchases/buy_screen.dart' show openBuy;
import 'demo_entry_interpreter.dart';
import 'speech_bridge.dart' show toRomanTranscript;
import '../../l10n/l10n.dart';

enum _DraftStatus { pending, confirmed, cancelled }

sealed class _Turn {}

class _UserTurn extends _Turn {
  _UserTurn(this.text);
  final String text;
}

class _ReplyTurn extends _Turn {
  _ReplyTurn(this.text, {this.asks = false});
  final String text;

  /// It asks for something the record still needs.
  final bool asks;
}

/// "Which product was it?" with a button for each.
class _ChoiceTurn extends _Turn {
  _ChoiceTurn(this.reply);
  final ChoiceReply reply;
  Product? picked;

  String get speech =>
      '${reply.text} ${reply.choices.map((p) => p.name).join(', ')}.';
}

class _DraftTurn extends _Turn {
  _DraftTurn(this.draft);
  TransactionDraft draft;
  _DraftStatus status = _DraftStatus.pending;

  /// Confirmed without a connection: kept on the phone, sent later.
  bool waiting = false;
}

/// Several items said in one sentence, each checked. Only the ones that are fine are saved.
class _ItemsTurn extends _Turn {
  _ItemsTurn(this.reply) : drafts = reply.drafts;
  final ItemsReply reply;

  /// The items that can be recorded, as the owner may have edited them.
  final List<TransactionDraft> drafts;
  _DraftStatus status = _DraftStatus.pending;

  /// Some were kept on the phone without a connection, to be sent later.
  bool waiting = false;

  int get total => drafts.fold(0, (sum, d) => sum + d.amount);
}

/// Something the assistant will do once the owner says yes: write credit, record money a
/// customer paid back, share a reminder. [run] does it and says what was done (null: it failed).
class _ActionTurn extends _Turn {
  _ActionTurn(this.text, this.yesLabel, this.run);
  final String text;
  final String yesLabel;
  final Future<String?> Function() run;
  _DraftStatus status = _DraftStatus.pending;
  bool working = false;
}

/// A customer paid their credit: the customers who owe, for the owner to choose who.
/// [amountPaisa]: what was said, if anything ("Hari paid 500").
class _PayerTurn extends _Turn {
  _PayerTurn(this.text, this.customers, {this.amountPaisa});
  final String text;
  final List<CustomerBalance> customers;
  final int? amountPaisa;
  CustomerBalance? picked;
  bool cancelled = false;
  bool get open => picked == null && !cancelled;
}

/// The money one customer paid toward what they owe, to record on yes: how much (all they
/// owe unless said) and how (cash, or straight into the shop's eSewa).
class _PaymentTurn extends _Turn {
  _PaymentTurn(this.customer, this.amountPaisa, {this.note});
  final CustomerBalance customer;
  int amountPaisa;
  bool esewa = false;
  /// Said before the question: "Hari owes only रु 400."
  String? note;
  _DraftStatus status = _DraftStatus.pending;
  bool working = false;
  /// What was done, once recorded.
  String? done;

  String get question => [
    ?note,
    amountPaisa == customer.owedPaisa
        ? tr('{name} paid all {amount} they owed, in {method}?',
            {'name': customer.name, 'amount': Fmt.paisa(amountPaisa), 'method': esewa ? 'eSewa' : tr('cash')})
        : tr('{name} paid {amount} of the {owed} they owe, in {method}?', {
            'name': customer.name,
            'amount': Fmt.paisa(amountPaisa),
            'owed': Fmt.paisa(customer.owedPaisa),
            'method': esewa ? 'eSewa' : tr('cash'),
          }),
  ].join(' ');

  String get text => done ?? question;
}

/// Who owes: the unpaid invoices, each opening its invoice.
class _InvoicesTurn extends _Turn {
  _InvoicesTurn(this.text, this.invoices);
  final String text;
  final List<Invoice> invoices;
}

/// Advice on the shop (an AI model on the server, or its rules), while it loads and after.
class _AdviceTurn extends _Turn {
  _AdviceTurn(this.question);
  final String question;
  InsightReport? report;
  String? failed;
}

/// The mic: idle, listening to the owner, or working out what they said.
enum _Voice { idle, listening, working }

class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key, required this.appState, this.header, this.bigMic = false});

  final AppState appState;

  /// In place of the page's title: Simplified's shop name and boxes.
  final Widget? header;

  /// Simplified's home: one big round button in the middle opens the mic (typing is a
  /// small button beside it), the greeting is said aloud when the app opens, and an
  /// answer to something said is said aloud too.
  final bool bigMic;

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _turns = <_Turn>[];
  final _input = TextEditingController();
  final _scroll = ScrollController();
  /// The "voice input is coming" panel, where the phone can't do speech to text (web).
  bool _listening = false;
  bool _processing = false;
  Timer? _timer;

  _Voice _voice = _Voice.idle;
  int _seconds = 0;
  Timer? _tick;

  /// The last message was spoken, not typed.
  bool _byVoice = false;

  /// Simplified: the box to type in is open.
  bool _typing = false;

  /// Answers are said aloud: with Voice Assisted, or in Simplified when the owner spoke.
  bool get _aloud => app.voice || (widget.bigMic && _byVoice);

  @override
  void initState() {
    super.initState();
    // Simplified starts the conversation: the greeting is said once each time the app opens.
    if (widget.bigMic && !app.greeted) {
      app.greeted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) app.talk(_greeting, always: true);
      });
    }
  }


  AppState get app => widget.appState;

  String get _greeting => widget.bigMic
      ? tr('Namaste {name}! Tap the big button below and tell me what you sold or bought.', {
          'name': app.business.firstName,
        })
      : app.simple
      ? tr('How can I help?')
      : tr('Namaste {name}! What would you like help with today?', {
          'name': app.business.firstName,
        });

  String get _latestReply {
    for (final turn in _turns.reversed) {
      if (turn is _ReplyTurn) return turn.text;
      if (turn is _ChoiceTurn) return turn.speech;
      if (turn is _DraftTurn) return _draftSpeech(turn);
      if (turn is _ItemsTurn) return _itemsSpeech(turn);
      if (turn is _ActionTurn) return turn.text;
      if (turn is _InvoicesTurn) return turn.text;
      if (turn is _AdviceTurn) return turn.report?.summary ?? '';
      if (turn is _PayerTurn) return turn.text;
      if (turn is _PaymentTurn) return turn.text;
    }
    return _greeting;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tick?.cancel();
    if (_voice == _Voice.listening) app.speechInput.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Until when the chat keeps itself scrolled to the newest reply as it grows.
  DateTime _followUntil = DateTime(0);

  void _scrollToEnd() {
    // A reply can grow after its first frame (on the web, text is measured again once a
    // font arrives): keep following it for a moment, so its buttons never stay hidden
    // below the message box.
    _followUntil = DateTime.now().add(const Duration(seconds: 2));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final reduce = MediaQuery.disableAnimationsOf(context);
      final target = _scroll.position.maxScrollExtent;
      reduce
          ? _scroll.jumpTo(target)
          : _scroll.animateTo(
              target,
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeOut,
            );
    });
  }

  bool _onScrollMetrics(ScrollMetricsNotification n) {
    if (DateTime.now().isBefore(_followUntil) &&
        n.metrics.pixels < n.metrics.maxScrollExtent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
    return false;
  }

  /// The owner scrolled the chat themselves: stop following.
  bool _onUserScroll(UserScrollNotification n) {
    if (n.direction != ScrollDirection.idle) _followUntil = DateTime(0);
    return false;
  }

  /// Answers [text]. [shown] is what goes in the owner's bubble when it differs: for
  /// speech, the words as they were said, while the assistant reads [text].
  ///
  /// [heard]: it was spoken. The answer is then said aloud, and the assistant goes on by
  /// voice (asks what is missing, or yes or no to save).
  void _send(String text, {String? shown, Heard? heard}) {
    final message = text.trim();
    if (message.isEmpty || _processing) return;
    _input.clear();

    setState(() {
      _listening = false;
      _processing = true;
      _turns.add(_UserTurn(shown?.trim() ?? message));
    });
    _scrollToEnd();
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      setState(() {
        _processing = false;
        _turns.add(_respond(message));
      });
      // The answer, said only with Voice Assisted. Nothing more is asked by voice here:
      // a sale or a purchase opens its own screen, which does the asking.
      if (_aloud) app.speak(_speechOf(_turns.last));
      _scrollToEnd();
    });
  }

  /// "Bill Hari for 2 coin purses", "make an invoice", "हरिलाई बिल बनाउनुहोस्": a bill
  /// for a customer.
  static bool _billFor(String message) =>
      // "paid the phone bill for 500" is an expense.
      !RegExp(r'\b(paid|spent|pay|tiryo|tireko)\b|तिर|खर्च', caseSensitive: false).hasMatch(message) &&
      (RegExp(r'\b(invoice|bill to|bill for|make (?:a |the )?bill|send (?:a |the )?bill)\b', caseSensitive: false)
          .hasMatch(message) ||
          RegExp(r'बिल बनाउ|बिल पठाउ|बिल काट|इनभ्वाइस|बिजक').hasMatch(message));

  /// "How can I improve my business?", "business insight", "सुझाव दिनुहोस्": advice.
  static bool _wantsAdvice(String message) =>
      RegExp(r'\b(insights?|advice|advise|suggest(?:ion)?s?|tips?|improve|grow(?:th)?|strategy)\b|'
              r'how (?:can|do|should) i (?:sell|earn|make|do) (?:more|better)|business (?:analysis|review)|'
              r'\b(sujhav|salah|sudhar)\w*',
              caseSensitive: false)
          .hasMatch(message) ||
      RegExp(r'सुझाव|सल्लाह|सुधार|व्यापार बढाउ|व्यापार कसरी|कसरी बढी (?:बेच|कमाउ)|बढी नाफा कसरी').hasMatch(message);

  /// Advice on the shop: from the server (an AI model, or its rules), shown here in short with
  /// the way to Insights for the rest. Without the server, the Insights screen's own tips.
  Future<void> _advise(String message) async {
    setState(() => _turns.add(_UserTurn(message)));
    _scrollToEnd();
    final b = app.backend;
    if (b == null) {
      _say(tr('Open Insights for tips from your records. Sign in to get advice written for your shop.'));
      return;
    }
    final turn = _AdviceTurn(message);
    setState(() => _turns.add(turn));
    _scrollToEnd();
    try {
      final report = await b.shop.insights(language: app.language.code, question: message);
      if (!mounted) return;
      setState(() => turn.report = report);
      if (_aloud) app.speak(report.speech);
    } on ApiException catch (e) {
      if (mounted) setState(() => turn.failed = e.message);
    } catch (_) {
      if (mounted) setState(() => turn.failed = tr('Advice could not be loaded. Check the connection and try again.'));
    }
    _scrollToEnd();
  }

  /// A spoken bill goes to the Sell screen, which fills itself from what was said and
  /// asks for the rest (the customer, their number) by voice.
  void _toSell(Heard heard) {
    if (!app.canInvoice || app.offline) {
      // No invoice without sign-in and a connection: the sale is recorded here instead.
      final command = RegExp(r'\b(?:sold|sell|bech\w*|bikri)\b').hasMatch(heard.command) ? heard.command : 'sold ${heard.command}';
      _send(command, shown: heard.said, heard: heard);
      _say(tr('Invoices need Google sign-in and a connection. You can record the sale here instead.'));
      return;
    }
    setState(() => _turns.add(_UserTurn(heard.said)));
    _say(tr('Opening Sell to make the bill. I’ll ask for anything missing.'));
    openSell(context, app, heard: heard);
  }

  _Turn _respond(String message, {Product? product}) {
    final reply = AssistantBrain(
      products: app.products,
      metrics: app.metrics,
    ).respond(message, product: product);
    return switch (reply) {
      DraftReply(:final draft) => _DraftTurn(draft),
      ItemsReply() => _ItemsTurn(reply),
      TextReply(:final text, :final asks) => _ReplyTurn(text, asks: asks),
      ChoiceReply() => _ChoiceTurn(reply),
    };
  }

  String _speechOf(_Turn turn) => switch (turn) {
    _ReplyTurn(:final text) => text,
    _ChoiceTurn() => turn.speech,
    _DraftTurn() => _draftSpeech(turn),
    _ItemsTurn() => _itemsSpeech(turn),
    _ActionTurn(:final text) => text,
    _InvoicesTurn(:final text) => text,
    _AdviceTurn() => turn.report?.speech ?? '',
    _PayerTurn(:final text) => text,
    _PaymentTurn() => turn.text,
    _UserTurn(:final text) => text,
  };

  /// An answer from the assistant that isn't about the message (the mic, mostly).
  /// [aloud]: in a spoken conversation (said only with Voice Assisted; the app waits for
  /// it before listening again).
  void _say(String text, {bool aloud = false}) {
    setState(() => _turns.add(_ReplyTurn(text)));
    if (aloud || (widget.bigMic && _byVoice)) {
      app.talk(text, always: widget.bigMic);
    } else if (app.voice) {
      app.speak(text);
    }
    _scrollToEnd();
  }

  // ---- Speaking to the assistant ----

  Future<void> _onMic() async {
    final input = app.speechInput;
    if (!input.available) {
      // No speech models here (the web demo): show what voice input does.
      setState(() => _listening = true);
      return;
    }
    if (!input.canListen) {
      if (input.setup == SpeechSetup.failed) {
        _say(tr('Voice input could not be set up on this phone. Trying again now; you can type meanwhile.'));
      } else {
        _say(tr('Voice input is still being set up on this phone ({percent}%). Try again in a moment, or type.',
            {'percent': '${(input.progress * 100).floor()}'}));
      }
      input.prepare();
      return;
    }
    app.speech.stop();
    // A screen reader speaks first, then the phone listens, so its voice isn't recorded.
    if (app.voice && MediaQuery.accessibleNavigationOf(context)) {
      await announceToScreenReader(
        tr('Listening in {language}. Speak, then double-tap Done.', {'language': app.language.label}),
        language: app.language.code,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2800));
      if (!mounted) return;
    }
    final started = await input.start();
    if (!mounted) return;
    if (!started) {
      _say(tr('BizAble needs the microphone to hear you. Allow it in your phone’s settings, or type instead.'));
      return;
    }
    setState(() {
      _voice = _Voice.listening;
      _seconds = 0;
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _seconds++);
      if (_seconds >= 30) _finishVoice();
    });
    // Stops by itself when the owner stops talking.
    input.quiet().then((_) {
      if (mounted && _voice == _Voice.listening) _finishVoice();
    });
  }

  Future<void> _finishVoice() async {
    if (_voice != _Voice.listening) return;
    _tick?.cancel();
    setState(() => _voice = _Voice.working);
    Heard? heard;
    String? failed;
    try {
      heard = await app.speechInput.finish(app.language.code);
    } catch (e) {
      failed = '$e';
    }
    if (!mounted) return;
    setState(() => _voice = _Voice.idle);
    _byVoice = true;
    if (failed != null) {
      _say(tr('Voice input stopped working on this phone. Please type instead.'));
    } else if (heard == null || heard.isEmpty) {
      _say(tr('I didn’t catch that. Try again a little closer to the phone, or type it.'));
    } else {
      await _route(heard);
    }
  }

  /// A spoken message, worked out on the phone to see what the owner is here for. One
  /// answer comes back here, and nothing more is asked by voice:
  /// - a sale: Sell, which fills itself and asks for the rest, as a conversation;
  /// - stock bought: Buy stock, the same;
  /// - who owes: the unpaid invoices; a reminder, or credit with no goods: a card to confirm;
  /// - an expense, stock or a question: the answer (an expense is confirmed on screen);
  /// - not clear: what it can do.
  Future<void> _route(Heard heard) async {
    if (await _answerPayment(heard, byVoice: true)) return;
    if (_wantsAdvice('${heard.said} ${heard.command}')) return _advise(heard.said);
    final reader = SaleFromSpeech(products: app.products, metrics: app.metrics);
    final said = reader.read(heard);
    final intent = _intentOf(said, heard);
    final onCredit = said.paidBy == PaidBy.credit && intent == SpokenIntent.sell;
    // "हरिलाई ५०० उधारो": rupees on credit, with no goods.
    if (onCredit && !said.namesItems && said.amount != null) return _creditAmount(heard, said, byVoice: true);
    if (intent == SpokenIntent.sell || _billFor('${heard.command} ${heard.said}')) return _toSell(heard);
    // Stock bought: found again with the purchase matching (a product with none left is
    // still a product to buy).
    if (intent == SpokenIntent.buy && reader.read(heard, buying: true).items.any((i) => i.productId != null)) {
      return _toBuy(heard);
    }
    switch (intent) {
      case SpokenIntent.collect || SpokenIntent.owing || SpokenIntent.remind:
        return _aboutCredit(intent, heard, said, byVoice: true);
      case SpokenIntent.order when said.items.any((i) => i.productId != null):
        return _order(heard, said, byVoice: true);
      case SpokenIntent.other:
        setState(() => _turns.add(_UserTurn(heard.said)));
        return _say(tr('I didn’t get that. Say what you sold or bought, ask about your stock, or who owes you.'));
      default:
        _send(heard.command, shown: heard.said, heard: heard);
    }
  }

  /// What [said] is for. "Someone paid their udharo" is money in, though the model may take
  /// "udharo" for a sale on credit: clear words for a customer paying win when no goods are named.
  static SpokenIntent _intentOf(FormSaid said, Heard heard) {
    const keep = {SpokenIntent.collect, SpokenIntent.owing, SpokenIntent.remind, SpokenIntent.order};
    if (!said.namesItems &&
        !keep.contains(said.intent) &&
        SaleFromSpeech.intentOf('${heard.command} ${heard.said}'.toLowerCase()) == SpokenIntent.collect) {
      return SpokenIntent.collect;
    }
    return said.intent == SpokenIntent.other && said.namesItems ? SpokenIntent.sell : said.intent;
  }

  /// Words taken for a name that are not one: "customer paid", "ग्राहकले तिर्यो".
  static bool _realName(String name) {
    const generic = {'customer', 'grahak', 'someone', 'somebody', 'paid', 'pay', 'paisa', 'udharo', 'tiryo', 'le',
        'kasai', 'kohi', 'their', 'his', 'her', 'money', 'payment'};
    final words = _sound(name).split(' ');
    return words.isNotEmpty && !words.any((w) => generic.contains(w) || generic.contains('${w}a'));
  }

  /// Spoken stock bought goes to Buy stock, which fills itself from what was said and asks
  /// for the rest.
  void _toBuy(Heard heard) {
    setState(() => _turns.add(_UserTurn(heard.said)));
    _say(tr('Opening Buy stock. I’ll ask for anything missing.'));
    openBuy(context, app, heard: heard);
  }

  // ---- Credit (उधारो), money paid back, reminders, orders ----

  /// Typed, as said: credit, money a customer paid back, who owes, a reminder or an order is
  /// worked out by BizAble's own model; anything else is answered as before.
  void _typed(String text) {
    final message = text.trim();
    if (message.isEmpty || _processing) return;
    _byVoice = false;
    if (_waitingOnPayment) {
      _input.clear();
      _answerPayment(Heard(message, message), byVoice: false).then((done) {
        if (!done) _typedOn(message);
      });
      return;
    }
    _typedOn(message);
  }

  void _typedOn(String message) {
    if (_wantsAdvice(message)) {
      _input.clear();
      _advise(message);
      return;
    }
    if (FormTagger.current != null) {
      final heard = Heard(message, message);
      final said = SaleFromSpeech(products: app.products, metrics: app.metrics).read(heard);
      final intent = _intentOf(said, heard);
      Future<void> Function()? handle;
      if (said.paidBy == PaidBy.credit && intent == SpokenIntent.sell && !said.namesItems && said.amount != null) {
        handle = () => _creditAmount(heard, said, byVoice: false);
      } else if (intent == SpokenIntent.owing || intent == SpokenIntent.remind || intent == SpokenIntent.collect) {
        handle = () => _aboutCredit(intent, heard, said, byVoice: false);
      } else if (intent == SpokenIntent.order && said.items.any((i) => i.productId != null)) {
        handle = () => _order(heard, said, byVoice: false);
      }
      if (handle != null) {
        _input.clear();
        handle();
        return;
      }
    }
    _send(message);
  }

  void _tell(String text, bool byVoice) => _say(text);

  /// Credit, a customer's money and reminders need the server's customer book.
  bool _canCredit(bool byVoice) {
    if (app.canInvoice && !app.offline) return true;
    _tell(tr('Customers’ credit needs Google sign-in and a connection.'), byVoice);
    return false;
  }

  /// Shows [turn], done when the owner taps its button (not asked by voice: only Sell and
  /// Buy stock talk it through).
  Future<void> _offer(_ActionTurn turn, bool byVoice) async {
    setState(() => _turns.add(turn));
    _scrollToEnd();
    if (app.voice) app.speak(turn.text);
  }

  Future<void> _act(_ActionTurn turn) async {
    if (turn.status != _DraftStatus.pending || turn.working) return;
    setState(() => turn.working = true);
    final done = await turn.run();
    if (!mounted) return;
    setState(() {
      turn.working = false;
      if (done != null) turn.status = _DraftStatus.confirmed;
    });
    if (done != null) _say(done);
  }

  /// A name as it sounds, so "हरि", "Hari" and "hari" are one: romanized, without doubled
  /// letters or the last "a" ("Krishna" and "Krishn").
  static String _sound(String name) => toRomanTranscript(name)
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z ]'), '')
      .replaceAllMapped(RegExp(r'([a-z])\1+'), (m) => m.group(1)!)
      .replaceAll('sh', 's')
      .replaceAll('w', 'v')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .map((w) => w.length > 2 && w.endsWith('a') ? w.substring(0, w.length - 1) : w)
      .join(' ');

  /// The customers [name] could be: the one of that full name, else all whose name has
  /// each word said ("Hari" is Hari Gurung).
  static List<CustomerBalance> _customersCalled(String name, List<CustomerBalance> all) {
    final said = _sound(name);
    if (said.isEmpty) return const [];
    final exact = all.where((c) => _sound(c.name) == said).toList();
    if (exact.isNotEmpty) return exact;
    final words = said.split(' ');
    return all.where((c) => words.every(_sound(c.name).split(' ').contains)).toList();
  }

  /// What the unpaid [invoices] come to, said in a sentence or two.
  static String _unpaidText(List<Invoice> invoices, {String? name}) {
    if (invoices.isEmpty) {
      return name == null ? tr('Nobody owes you anything.') : tr('{name} doesn’t owe you anything.', {'name': name});
    }
    final total = invoices.fold<int>(0, (a, i) => a + i.amountDuePaisa);
    final overdue = invoices.where((i) => i.isOverdue).length;
    final people = {for (final i in invoices) i.party.name}.length;
    return [
      if (name != null)
        tr('{name} owes {amount} on {count} unpaid invoices.',
            {'name': invoices.first.party.name, 'amount': Fmt.paisa(total), 'count': '${invoices.length}'})
      else
        tr('{count} unpaid invoices from {people} customers: {amount} in all.',
            {'count': '${invoices.length}', 'people': '$people', 'amount': Fmt.paisa(total)}),
      if (overdue == 1) tr('One of them is overdue.') else if (overdue > 1) tr('{count} of them are overdue.', {'count': '$overdue'}),
      tr('Customers pay them by eSewa with the pay link.'),
    ].join(' ');
  }

  /// Who owes: the unpaid invoices, all or one customer's; a reminder shares the pay link; a
  /// customer who paid their credit: the owner chooses who, then how much and how.
  Future<void> _aboutCredit(SpokenIntent intent, Heard heard, FormSaid said, {required bool byVoice}) async {
    setState(() => _turns.add(_UserTurn(heard.said)));
    _scrollToEnd();
    if (!_canCredit(byVoice)) return;
    if (intent == SpokenIntent.collect) return _whoPaid(said, byVoice: byVoice);
    final name = said.name;
    if (intent == SpokenIntent.remind) {
      if (name == null) return _tell(tr('Say who to remind, for example: remind Hari.'), byVoice);
      final owing = await attempt(context, () => app.backend!.shop.owing());
      if (owing == null || !mounted) return;
      final found = _customersCalled(name, owing);
      if (found.isEmpty) return _tell(tr('{name} doesn’t owe you anything.', {'name': name}), byVoice);
      if (found.length > 1) {
        return _tell(
          tr('More than one customer is called {name}: {list}. Say the full name.',
              {'name': name, 'list': found.map((c) => c.name).join(', ')}),
          byVoice,
        );
      }
      final c = found.single;
      return _offer(
        _ActionTurn(
          tr('{name} owes {amount}. Share a reminder with the eSewa pay link?', {'name': c.name, 'amount': Fmt.paisa(c.owedPaisa)}),
          tr('Share reminder'),
          () async {
            final text = await attempt(context, () => app.backend!.shop.reminder(c.id));
            if (text == null) return null;
            await SharePlus.instance.share(ShareParams(text: text));
            return tr('Reminder for {name} ready to send.', {'name': c.name});
          },
        ),
        byVoice,
      );
    }
    // Who owes: the unpaid invoices, oldest due first.
    final unpaid = await attempt(context, () => app.backend!.invoices.invoices(status: 'unpaid'));
    if (unpaid == null || !mounted) return;
    var list = unpaid.where((i) => i.amountDuePaisa > 0).toList()
      ..sort((a, b) => b.overdueDays != a.overdueDays ? b.overdueDays.compareTo(a.overdueDays) : a.date.compareTo(b.date));
    if (name != null) {
      final said = _sound(name).split(' ').where((w) => w.isNotEmpty).toList();
      final exact = list.where((i) => _sound(i.party.name) == said.join(' ')).toList();
      list = exact.isNotEmpty ? exact : list.where((i) => said.every(_sound(i.party.name).split(' ').contains)).toList();
    }
    final text = _unpaidText(list, name: name);
    if (list.isEmpty) return _tell(text, byVoice);
    setState(() => _turns.add(_InvoicesTurn(text, list)));
    _scrollToEnd();
    if (app.voice) app.speak(text);
  }

  // ---- A customer paid their credit ----

  /// "हरिले ५०० तिर्यो", "someone paid their udharo": the customers who owe, to choose from.
  /// A name said that is one customer goes straight to the payment.
  Future<void> _whoPaid(FormSaid said, {required bool byVoice}) async {
    final owing = await attempt(context, () => app.backend!.shop.owing());
    if (owing == null || !mounted) return;
    final all = owing.where((c) => c.owedPaisa > 0).toList()..sort((a, b) => b.owedPaisa.compareTo(a.owedPaisa));
    if (all.isEmpty) return _say(tr('Nobody owes you anything.'), aloud: byVoice);
    final amount = said.amount == null ? null : (said.amount! * 100).round();
    final name = said.name != null && _realName(said.name!) ? said.name : null;
    var choices = all;
    String? missing;
    if (name != null) {
      final found = _customersCalled(name, all);
      if (found.length == 1) return _askPayment(found.single, amount, byVoice: byVoice);
      if (found.isNotEmpty) {
        choices = found;
      } else {
        missing = tr('{name} doesn’t owe you anything.', {'name': name});
      }
    }
    final list = choices.take(8).map((c) => '${c.name}, ${Fmt.paisa(c.owedPaisa)}').join('; ');
    final text = [
      ?missing,
      choices.length == all.length
          ? tr('Who paid? Choose the customer: {list}.', {'list': list})
          : tr('Which {name}? {list}.', {'name': name!, 'list': list}),
    ].join(' ');
    setState(() => _turns.add(_PayerTurn(text, choices, amountPaisa: amount)));
    _scrollToEnd();
    _speak(text, byVoice);
  }

  void _speak(String text, bool byVoice) {
    if (byVoice) {
      app.talk(text, always: widget.bigMic);
    } else if (app.voice) {
      app.speak(text);
    }
  }

  void _pickPayer(_PayerTurn turn, CustomerBalance c, {bool byVoice = false}) {
    if (!turn.open) return;
    setState(() => turn.picked = c);
    _askPayment(c, turn.amountPaisa, byVoice: byVoice);
  }

  /// How much [c] paid (all they owe unless [said]) and how, to confirm.
  void _askPayment(CustomerBalance c, int? said, {required bool byVoice}) {
    String? note;
    var amount = said ?? c.owedPaisa;
    if (amount > c.owedPaisa) {
      note = tr('{name} owes only {amount}.', {'name': c.name, 'amount': Fmt.paisa(c.owedPaisa)});
      amount = c.owedPaisa;
    }
    final turn = _PaymentTurn(c, amount, note: note);
    setState(() => _turns.add(turn));
    _scrollToEnd();
    _speak('${turn.question} ${tr('Say yes to record it, or say the amount.')}', byVoice);
  }

  /// The question still waiting: who paid, or the payment to confirm.
  bool get _waitingOnPayment => _turns.isNotEmpty &&
      switch (_turns.last) {
        _PayerTurn(:final open) => open,
        _PaymentTurn(:final status) => status == _DraftStatus.pending,
        _ => false,
      };

  /// An answer to the question still waiting: a name (or "the first one") for who paid; for
  /// the payment, an amount, "all", cash or eSewa, yes or no. False: it isn't one.
  Future<bool> _answerPayment(Heard heard, {required bool byVoice}) async {
    if (!_waitingOnPayment) return false;
    final last = _turns.last;
    final words = '${heard.command} ${heard.said}'.toLowerCase();
    bool has(String pattern) => RegExp(pattern).hasMatch(words);
    const no = r'\b(?:no|nah|cancel|stop|hoina|haina|pardaina|chaidaina|chahindaina)\b|होइन|हैन|पर्दैन|चाहिँदैन|रद्द';
    if (last is _PayerTurn) {
      if (has(no)) {
        setState(() {
          _turns.add(_UserTurn(heard.said));
          last.cancelled = true;
        });
        _say(tr('Cancelled.'), aloud: byVoice);
        return true;
      }
      final reader = SaleFromSpeech(products: app.products, metrics: app.metrics);
      final name = reader.read(heard).name ?? heard.said;
      var found = _customersCalled(name, last.customers);
      if (found.isEmpty) found = _customersCalled(heard.said, last.customers);
      if (found.length != 1) {
        const first = ['first', 'pahilo', 'पहिलो'], second = ['second', 'dosro', 'दोस्रो'];
        if (first.any(words.contains)) found = [last.customers.first];
        if (second.any(words.contains) && last.customers.length > 1) found = [last.customers[1]];
      }
      if (found.length != 1) return false;
      setState(() {
        _turns.add(_UserTurn(heard.said));
        last.picked = found.single;
      });
      final amount = reader.read(heard).amount;
      _askPayment(found.single, amount == null ? last.amountPaisa : (amount * 100).round(), byVoice: byVoice);
      return true;
    }
    final turn = last as _PaymentTurn;
    const yes = r'\b(?:yes|yeah|ok|okay|sure|save|record|ho|hunchha|huncha|hajur|thik|thikcha)\b|हो|हुन्छ|हजुर|ठिक|ठीक|गर्नुहोस्';
    final digits = RegExp(r'\d+(?:\.\d+)?').firstMatch(L.latin(heard.said)) ??
        RegExp(r'\d+(?:\.\d+)?').firstMatch(heard.command);
    final esewa = has(r'e\s*-?\s*sewa|ई\s*सेवा|इसेवा'), cash = has(r'\b(?:cash|nagad)\b|क्यास|नगद');
    final everything = has(r'\b(?:all|everything|sabai|pura|purai|full)\b|सबै|पुरै|पूरै');
    if (digits == null && !esewa && !cash && !everything && !has(yes) && !has(no)) return false;
    setState(() => _turns.add(_UserTurn(heard.said)));
    if (has(no) && digits == null && !esewa && !cash) {
      setState(() => turn.status = _DraftStatus.cancelled);
      _say(tr('Cancelled.'), aloud: byVoice);
      return true;
    }
    var changed = false;
    // The card, changed, comes again after the owner's answer.
    void askAgain() {
      setState(() => _turns
        ..remove(turn)
        ..add(turn));
      _scrollToEnd();
      _speak(turn.question, byVoice);
    }

    turn.note = null;
    if (digits != null) {
      final paisa = (num.parse(digits.group(0)!) * 100).round();
      if (paisa <= 0 || paisa > turn.customer.owedPaisa) {
        turn.note = tr('{name} owes only {amount}.', {'name': turn.customer.name, 'amount': Fmt.paisa(turn.customer.owedPaisa)});
        askAgain();
        return true;
      }
      turn.amountPaisa = paisa;
      changed = true;
    } else if (everything) {
      turn.amountPaisa = turn.customer.owedPaisa;
      changed = true;
    }
    if (esewa || cash) {
      turn.esewa = esewa;
      changed = true;
    }
    if (changed && !has(yes)) {
      askAgain();
      return true;
    }
    await _recordPayment(turn, byVoice: byVoice);
    return true;
  }

  /// Records what [turn]'s customer paid, toward their oldest unpaid bills first.
  Future<void> _recordPayment(_PaymentTurn turn, {bool byVoice = false}) async {
    if (turn.status != _DraftStatus.pending || turn.working) return;
    setState(() => turn.working = true);
    final c = turn.customer;
    final after = await attempt(context, () => app.backend!.shop.payToward(c.id, turn.amountPaisa, esewa: turn.esewa));
    if (!mounted) return;
    if (after == null) {
      setState(() => turn.working = false);
      return;
    }
    app.refresh().catchError((Object _) {});
    final how = turn.esewa ? 'eSewa' : tr('cash');
    final done = after.balancePaisa > 0
        ? tr('{amount} received from {name} in {method}. They still owe {left}.',
            {'amount': Fmt.paisa(turn.amountPaisa), 'name': c.name, 'method': how, 'left': Fmt.paisa(after.balancePaisa)})
        : tr('{amount} received from {name} in {method}. They have paid everything they owed.',
            {'amount': Fmt.paisa(turn.amountPaisa), 'name': c.name, 'method': how});
    setState(() {
      turn.working = false;
      turn.status = _DraftStatus.confirmed;
      turn.done = done;
    });
    _scrollToEnd();
    _speak(done, byVoice);
  }

  /// "हरिलाई ५०० उधारो": rupees on a customer's credit, with no goods. A bill with one line,
  /// so it is in Who owes you, with its reminder and pay link, like any unpaid bill.
  Future<void> _creditAmount(Heard heard, FormSaid said, {required bool byVoice}) async {
    setState(() => _turns.add(_UserTurn(heard.said)));
    _scrollToEnd();
    if (!_canCredit(byVoice)) return;
    final name = said.name, amount = said.amount;
    if (name == null || amount == null) {
      return _tell(tr('Say whose credit it is and how much, for example: Hari 500 on credit.'), byVoice);
    }
    final paisa = (amount * 100).round();
    // "हरि" is Hari Gurung when he is the one Hari who owes: his credit goes with the rest.
    final owing = await attempt(context, () => app.backend!.shop.owing());
    if (owing == null || !mounted) return;
    final known = _customersCalled(name, owing);
    final who = known.length == 1 ? known.single : null;
    return _offer(
      _ActionTurn(
        tr('Write {amount} as credit to {name}?', {'amount': Fmt.paisa(paisa), 'name': who?.name ?? name}),
        tr('Save on credit'),
        () async {
          final made = await attempt(
            context,
            () => app.backend!.invoices.createInvoice(
              customerName: who?.name ?? name,
              customerPhone: who?.phone,
              lines: [InvoiceLineDraft(description: tr('Credit'), quantity: '1', unit: 'pcs', ratePaisa: paisa)],
            ),
          );
          if (made == null) return null;
          app.refresh().catchError((Object _) {});
          final owing = await app.backend!.shop.owing().catchError((Object _) => <CustomerBalance>[]);
          final all = owing.where((c) => c.id == made.party.id).firstOrNull?.owedPaisa ?? paisa;
          return all > paisa
              ? tr('{amount} written as credit to {name}. They owe {total} in all.',
                  {'amount': Fmt.paisa(paisa), 'name': made.party.name, 'total': Fmt.paisa(all)})
              : tr('{amount} written as credit to {name}.', {'amount': Fmt.paisa(paisa), 'name': made.party.name});
        },
      ),
      byVoice,
    );
  }

  /// "२५ केजी चामल मगाउनुहोस्": the order for that product, with the amount said, to send to
  /// the dealer.
  Future<void> _order(Heard heard, FormSaid said, {required bool byVoice}) async {
    final item = said.items.firstWhere((i) => i.productId != null);
    final product = app.products.firstWhere((p) => p.id == item.productId);
    setState(() => _turns.add(_UserTurn(heard.said)));
    final unit = item.unit;
    final sameUnit = unit == null || unit == product.unit || (unit == 'pcs' && product.unit == 'pcs');
    _say(tr('Opening the order for {name}. Choose the dealer, then send.', {'name': product.name}), aloud: byVoice);
    await openOrder(context, app, product, quantity: sameUnit ? item.quantity : null);
  }

  Future<void> _cancelVoice() async {
    _tick?.cancel();
    setState(() => _voice = _Voice.idle);
    await app.speechInput.cancel();
  }

  // ---- Several items ----

  String _itemsSpeech(_ItemsTurn turn) {
    if (turn.status == _DraftStatus.confirmed) {
      return tr('{count} records saved.', {'count': '${turn.drafts.length}'});
    }
    final parts = <String>[
      if (turn.drafts.isNotEmpty)
        tr('Please check these {count} items: {list}. Total {total} rupees.', {
          'count': '${turn.drafts.length}',
          'list': turn.drafts.map((d) => '${d.description}, ${Fmt.grouped(d.amount)}').join('; '),
          'total': Fmt.grouped(turn.total),
        }),
      for (final problem in turn.reply.problems) tr('Not added: {what}', {'what': problem.problem!}),
      if (turn.reply.note != null) turn.reply.note!,
    ];
    return parts.join(' ');
  }

  /// Saves every item that is fine. A cash sale of products becomes one receipt with a
  /// line for each, like the Sell screen; anything else is saved record by record.
  Future<void> _confirmItems(_ItemsTurn turn) async {
    final drafts = turn.drafts;
    final receipt = turn.reply.type == TransactionType.sale && drafts.every(_asReceipt);
    if (receipt) {
      final made = await attempt(
        context,
        () => app.backend!.invoices.createInvoice(
          cashSale: true,
          lines: [
            for (final d in drafts)
              InvoiceLineDraft(
                productId: d.productId,
                description: d.description,
                quantity: d.quantity! == d.quantity!.roundToDouble() ? '${d.quantity!.round()}' : '${d.quantity}',
                unit: d.unit ?? 'pcs',
                ratePaisa: d.unitPrice! * 100,
              ),
          ],
        ),
      );
      if (made == null || !mounted) return;
      app.refresh();
      setState(() => turn.status = _DraftStatus.confirmed);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Sale saved. Receipt {number} made.', {'number': made.title})), persist: false),
      );
    } else {
      var waiting = false;
      for (var i = 0; i < drafts.length; i++) {
        final saved = await attempt(context, () => app.recordDraft(drafts[i]));
        if (saved == null || !mounted) {
          // Stop at the first that failed; what was saved stays saved, and the rest can be said again.
          if (mounted && i > 0) {
            setState(() => drafts.removeRange(0, i));
            _say(tr('{count} of the items were saved. The rest were not; try them again.', {'count': '$i'}));
          }
          return;
        }
        waiting |= saved.isPending;
      }
      setState(() {
        turn.status = _DraftStatus.confirmed;
        turn.waiting = waiting;
      });
      final text = waiting
          ? tr('{count} records saved on this phone. They will be sent when you are back online.', {'count': '${drafts.length}'})
          : tr('{count} records saved.', {'count': '${drafts.length}'});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
      if (app.voice) app.speak(text);
    }
    _scrollToEnd();
  }

  Future<void> _editItem(_ItemsTurn turn, int index) async {
    final edited = await showTransactionForm(
      context,
      appState: app,
      initial: turn.drafts[index],
      title: tr('Edit this record'),
      submitLabel: tr('Update preview'),
    );
    if (edited != null && mounted) setState(() => turn.drafts[index] = edited);
  }

  /// The owner picked a product: answer their message again with it.
  void _pick(_ChoiceTurn turn, Product product) {
    if (turn.picked != null || _processing) return;
    setState(() {
      turn.picked = product;
      _turns
        ..add(_UserTurn(product.name))
        ..add(_respond(turn.reply.message, product: product));
    });
    if (app.voice) app.speak(_speechOf(_turns.last));
    _scrollToEnd();
  }

  String _draftSpeech(_DraftTurn turn) {
    final d = turn.draft;
    if (turn.status == _DraftStatus.confirmed) {
      return tr('{what} was recorded.', {'what': d.description});
    }
    final kind = _kindOf(d);
    if (d.quantity != null) {
      return tr(
        'Please check this {kind}: {what} at {price} rupees each, for a total of {total} rupees.',
        {
          'kind': kind,
          'what': d.description,
          'price': d.unitPrice,
          'total': Fmt.grouped(d.amount),
        },
      );
    }
    return tr('Please check this {kind}: {what}, {total} rupees.', {
      'kind': kind,
      'what': d.description,
      'total': Fmt.grouped(d.amount),
    });
  }

  /// A cash sale of one product, priced as quantity × price: made into a paid receipt.
  bool _asReceipt(TransactionDraft d) {
    final method = d.paymentMethod?.toLowerCase();
    return app.canInvoice &&
        !app.offline &&
        d.type == TransactionType.sale &&
        d.productId != null &&
        d.quantity != null &&
        d.unitPrice != null &&
        (method == null || method == 'cash') &&
        d.amount == (d.quantity! * d.unitPrice!).round();
  }

  Future<void> _confirm(_DraftTurn turn) async {
    final d = turn.draft;
    if (_asReceipt(d)) {
      final q = d.quantity!;
      final receipt = await attempt(
        context,
        () => app.backend!.invoices.createInvoice(
          cashSale: true,
          lines: [
            InvoiceLineDraft(
              productId: d.productId,
              description: d.description,
              quantity: q == q.roundToDouble() ? '${q.round()}' : '$q',
              unit: d.unit ?? 'pcs',
              ratePaisa: d.unitPrice! * 100,
            ),
          ],
        ),
      );
      if (receipt == null || !mounted) return;
      app.refresh();
      setState(() => turn.status = _DraftStatus.confirmed);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Sale saved. Receipt {number} made.', {'number': receipt.title})),
          persist: false,
          action: SnackBarAction(
            label: tr('Open'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => InvoiceDetailScreen(appState: app, invoice: receipt),
              ),
            ),
          ),
        ),
      );
      _scrollToEnd();
      return;
    }
    final saved = await saveRecord(context, app, d);
    if (saved == null || !mounted) return;
    setState(() {
      turn.status = _DraftStatus.confirmed;
      turn.waiting = saved.isPending;
    });
    _scrollToEnd();
  }

  Future<void> _edit(_DraftTurn turn) async {
    final edited = await showTransactionForm(
      context,
      appState: app,
      initial: turn.draft,
      title: tr('Edit this record'),
      submitLabel: tr('Update preview'),
    );
    if (edited != null && mounted) setState(() => turn.draft = edited);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final chips = [
      (BizIcons.box, tr('Check stock'), () => _send('Check stock')),
      (
        BizIcons.plus,
        tr('What should I order?'),
        () => _send('What should I order?'),
      ),
      if (!app.simple) ...[
        (BizIcons.chart, tr('Today’s summary'), () => _send('Today’s summary')),
        (
          BizIcons.insights,
          tr('Best seller'),
          () => _send('Best seller this month'),
        ),
      ],
    ];
    return Column(
      children: [
        widget.header ??
            PageHeader(
              title: tr('BizAble Assistant'),
              actions: [
                BizIconButton(
                  icon: BizIcons.speaker,
                  label: tr('Read latest reply aloud'),
                  onPressed: () => app.speak(_latestReply),
                ),
              ],
            ),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: NotificationListener<UserScrollNotification>(
              onNotification: _onUserScroll,
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: _onScrollMetrics,
                child: ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
                  children: [
                    Center(
                      child: Text(
                        tr('Today'),
                        style: TextStyle(
                          color: p.muted,
                          fontSize: BizType.readable,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _AssistantBubble(
                      text: _greeting,
                      onReadAloud: () => app.speak(_greeting),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(
                        left: 44,
                        top: 5,
                        bottom: 18,
                      ),
                      child: Wrap(
                        spacing: 7,
                        runSpacing: 7,
                        children: [
                          for (final (icon, label, onTap) in chips)
                            _Chip(icon: icon, label: label, onTap: onTap),
                        ],
                      ),
                    ),
                    for (final turn in _turns)
                      switch (turn) {
                        _UserTurn() => _UserBubble(text: turn.text),
                        _ReplyTurn() => _AssistantBubble(
                          text: turn.text,
                          onReadAloud: () => app.speak(turn.text),
                        ),
                        _ChoiceTurn() => _ChoiceCard(
                          turn: turn,
                          onReadAloud: () => app.speak(turn.speech),
                          onPick: (product) => _pick(turn, product),
                        ),
                        _ItemsTurn() => _ItemsCard(
                          turn: turn,
                          voice: app.voice,
                          onReadAloud: () => app.speak(_itemsSpeech(turn)),
                          onConfirm: () => _confirmItems(turn),
                          onEdit: (i) => _editItem(turn, i),
                          onCancel: () => setState(() => turn.status = _DraftStatus.cancelled),
                        ),
                        _AdviceTurn() => _AdviceCard(
                          turn: turn,
                          onReadAloud: () => app.speak(turn.report?.speech ?? ''),
                          onMore: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => InsightsScreen(appState: app),
                          )),
                        ),
                        _InvoicesTurn() => _InvoicesCard(
                          turn: turn,
                          onReadAloud: () => app.speak(turn.text),
                          onOpen: (invoice) => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => InvoiceDetailScreen(appState: app, invoice: invoice),
                          )),
                        ),
                        _ActionTurn() => _ActionCard(
                          turn: turn,
                          onReadAloud: () => app.speak(turn.text),
                          onYes: () => _act(turn),
                          onCancel: () => setState(() => turn.status = _DraftStatus.cancelled),
                        ),
                        _PayerTurn() => _PayerCard(
                          turn: turn,
                          onReadAloud: () => app.speak(turn.text),
                          onPick: (c) => _pickPayer(turn, c),
                          onCancel: () => setState(() => turn.cancelled = true),
                        ),
                        _PaymentTurn() => _PaymentCard(
                          turn: turn,
                          onReadAloud: () => app.speak(turn.text),
                          onChanged: () => setState(() {}),
                          onYes: () => _recordPayment(turn),
                          onCancel: () => setState(() => turn.status = _DraftStatus.cancelled),
                        ),
                        _DraftTurn() => _DraftCard(
                          turn: turn,
                          simple: app.simple,
                          voice: app.voice,
                          onReadAloud: () => app.speak(_draftSpeech(turn)),
                          onConfirm: () => _confirm(turn),
                          onEdit: () => _edit(turn),
                          onCancel: () => setState(
                            () => turn.status = _DraftStatus.cancelled,
                          ),
                          onInsights: () => openInsights(context, app),
                        ),
                      },
                    if (_processing) const _Processing(),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.bigMic)
          _BigMic(
            demo: _listening,
            voice: _voice,
            seconds: _seconds,
            realVoice: app.speechInput.available || app.speechInput.onlineOn,
            language: app.language.label,
            typing: _typing,
            onMic: _onMic,
            onDone: _finishVoice,
            onStop: _cancelVoice,
            onType: () => setState(() => _typing = !_typing),
            onCancelDemo: () => setState(() => _listening = false),
            sample: AssistantBrain.sampleFor(app.products),
            onUseSample: () => _send(AssistantBrain.sampleFor(app.products)),
            controller: _input,
            onSend: () => _typed(_input.text),
          )
        else
        _Composer(
          listening: _listening,
          voice: _voice,
          seconds: _seconds,
          realVoice: app.speechInput.available || app.speechInput.onlineOn,
          language: app.language.label,
          onDone: _finishVoice,
          onStop: _cancelVoice,
          controller: _input,
          onMic: _onMic,
          onCancelVoice: () => setState(() => _listening = false),
          sample: AssistantBrain.sampleFor(app.products),
          onUseSample: () => _send(AssistantBrain.sampleFor(app.products)),
          onSend: () => _typed(_input.text),
        ),
      ],
    );
  }
}

String _kindOf(TransactionDraft d) => tr(
  d.type == TransactionType.sale
      ? 'sale'
      : (d.productId != null ? 'purchase' : 'expense'),
);

class _AssistantAvatar extends StatelessWidget {
  const _AssistantAvatar();

  @override
  Widget build(BuildContext context) => IconTile(
    icon: BizIcons.spark,
    background: context.palette.teal,
    foreground: Colors.white,
    size: 36,
    radius: 18,
    boxed: true,
  );
}

class _AssistantBubble extends StatelessWidget {
  const _AssistantBubble({required this.text, this.onReadAloud});

  final String text;
  final VoidCallback? onReadAloud;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BubbleBox(text: text),
                if (onReadAloud != null)
                  BizTextButton(
                    label: tr('Read aloud'),
                    icon: BizIcons.speaker,
                    onPressed: onReadAloud,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    required this.turn,
    required this.onReadAloud,
    required this.onPick,
  });

  final _ChoiceTurn turn;
  final VoidCallback onReadAloud;
  final ValueChanged<Product> onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BubbleBox(text: turn.reply.text),
                BizTextButton(
                  label: tr('Read aloud'),
                  icon: BizIcons.speaker,
                  onPressed: onReadAloud,
                ),
                const SizedBox(height: 6),
                if (turn.picked == null)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final product in turn.reply.choices)
                        BizButton(
                          label: product.name,
                          style: BizButtonStyle.secondary,
                          semanticLabel: tr('It was {name}', {
                            'name': product.name,
                          }),
                          onPressed: () => onPick(product),
                        ),
                    ],
                  )
                else
                  Text(
                    tr('You picked {name}.', {'name': turn.picked!.name}),
                    style: TextStyle(
                      color: p.muted,
                      fontSize: BizType.readable,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Something to do on yes: write credit, record money paid back, share a reminder.
class _ActionCard extends StatelessWidget {
  const _ActionCard({required this.turn, required this.onReadAloud, required this.onYes, required this.onCancel});

  final _ActionTurn turn;
  final VoidCallback onReadAloud;
  final VoidCallback onYes;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BubbleBox(text: turn.text),
                BizTextButton(label: tr('Read aloud'), icon: BizIcons.speaker, onPressed: onReadAloud),
                const SizedBox(height: 6),
                if (turn.status == _DraftStatus.pending)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      BizButton(label: turn.working ? tr('Saving…') : turn.yesLabel, onPressed: turn.working ? null : onYes),
                      BizButton(
                        label: tr('Cancel'),
                        style: BizButtonStyle.secondary,
                        onPressed: turn.working ? null : onCancel,
                      ),
                    ],
                  )
                else
                  Text(
                    turn.status == _DraftStatus.confirmed ? tr('Done.') : tr('Cancelled.'),
                    style: TextStyle(color: p.muted, fontSize: BizType.readable),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Who paid: a button for each customer who owes, with how much and if any of it is overdue.
class _PayerCard extends StatelessWidget {
  const _PayerCard({required this.turn, required this.onReadAloud, required this.onPick, required this.onCancel});

  final _PayerTurn turn;
  final VoidCallback onReadAloud;
  final ValueChanged<CustomerBalance> onPick;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _BubbleBox(text: turn.text),
                Align(
                  alignment: Alignment.centerLeft,
                  child: BizTextButton(label: tr('Read aloud'), icon: BizIcons.speaker, onPressed: onReadAloud),
                ),
                const SizedBox(height: 6),
                if (turn.open) ...[
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(color: p.border),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        for (final (i, c) in turn.customers.take(8).indexed) ...[
                          if (i > 0) Divider(height: 1, color: p.border),
                          Semantics(
                            button: true,
                            label: [
                              tr('{name} paid', {'name': c.name}),
                              tr('owes {amount}', {'amount': Fmt.paisa(c.owedPaisa)}),
                              if (c.overduePaisa > 0) tr('Overdue'),
                            ].join(', '),
                            excludeSemantics: true,
                            child: InkWell(
                              onTap: () => onPick(c),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minHeight: 56),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(c.name, style: TextStyle(color: p.text, fontWeight: BizType.bold)),
                                            Text(
                                              c.overduePaisa > 0
                                                  ? tr('{count} unpaid · Overdue', {'count': '${c.invoiceCount}'})
                                                  : tr('{count} unpaid', {'count': '${c.invoiceCount}'}),
                                              style: TextStyle(
                                                color: c.overduePaisa > 0 ? p.error : p.muted,
                                                fontSize: BizType.readable,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(Fmt.paisa(c.owedPaisa),
                                          style: TextStyle(color: p.text, fontWeight: BizType.heavy)),
                                      const SizedBox(width: 4),
                                      BizIcon(BizIcons.arrow, color: p.muted, size: 18),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: BizTextButton(label: tr('Cancel'), onPressed: onCancel),
                  ),
                ] else
                  Text(
                    turn.picked != null ? tr('{name} paid.', {'name': turn.picked!.name}) : tr('Cancelled.'),
                    style: TextStyle(color: p.muted, fontSize: BizType.readable),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The payment to record: the amount (changeable), cash or eSewa, and yes.
class _PaymentCard extends StatelessWidget {
  const _PaymentCard({
    required this.turn,
    required this.onReadAloud,
    required this.onChanged,
    required this.onYes,
    required this.onCancel,
  });

  final _PaymentTurn turn;
  final VoidCallback onReadAloud;
  final VoidCallback onChanged;
  final VoidCallback onYes;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final pending = turn.status == _DraftStatus.pending;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BubbleBox(text: turn.text),
                BizTextButton(label: tr('Read aloud'), icon: BizIcons.speaker, onPressed: onReadAloud),
                if (pending) ...[
                  const SizedBox(height: 6),
                  Segmented<bool>(
                    label: tr('Paid by'),
                    options: [(false, tr('Cash')), (true, 'eSewa')],
                    selected: turn.esewa,
                    onChanged: turn.working
                        ? (_) {}
                        : (v) {
                            turn.esewa = v;
                            onChanged();
                          },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      BizButton(
                        label: turn.working ? tr('Saving…') : tr('Record payment'),
                        icon: BizIcons.check,
                        onPressed: turn.working ? null : onYes,
                      ),
                      BizButton(
                        label: tr('Change amount'),
                        style: BizButtonStyle.secondary,
                        semanticLabel: tr('Change the amount {name} paid', {'name': turn.customer.name}),
                        onPressed: turn.working
                            ? null
                            : () async {
                                final amount = await askPaymentAmount(
                                  context,
                                  title: tr('Paid by {name}', {'name': turn.customer.name}),
                                  duePaisa: turn.customer.owedPaisa,
                                  confirm: tr('Use this amount'),
                                );
                                if (amount == null) return;
                                turn.amountPaisa = amount;
                                onChanged();
                              },
                      ),
                      BizButton(
                        label: tr('Cancel'),
                        style: BizButtonStyle.secondary,
                        onPressed: turn.working ? null : onCancel,
                      ),
                    ],
                  ),
                ] else if (turn.status == _DraftStatus.cancelled)
                  Text(tr('Cancelled.'), style: TextStyle(color: p.muted, fontSize: BizType.readable)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The unpaid invoices: who, which invoice, how much is still owed, and if it is overdue.
/// Each opens its invoice, with the pay link and reminder.
/// Advice in the chat: loading, then the summary and the first three, with the rest in
/// Insights.
class _AdviceCard extends StatelessWidget {
  const _AdviceCard({required this.turn, required this.onReadAloud, required this.onMore});

  final _AdviceTurn turn;
  final VoidCallback onReadAloud;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final report = turn.report;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: report != null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AdviceView(report: report, compact: true, onReadAloud: onReadAloud),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: BizTextButton(
                          label: tr('All advice and figures in Insights'),
                          icon: BizIcons.insights,
                          onPressed: onMore,
                        ),
                      ),
                    ],
                  )
                : _BubbleBox(
                    text: turn.failed ?? tr('Reading your figures… this takes a few seconds.'),
                  ),
          ),
        ],
      ),
    );
  }
}

class _InvoicesCard extends StatelessWidget {
  const _InvoicesCard({required this.turn, required this.onReadAloud, required this.onOpen});

  final _InvoicesTurn turn;
  final VoidCallback onReadAloud;
  final ValueChanged<Invoice> onOpen;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _BubbleBox(text: turn.text),
                const SizedBox(height: 6),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(color: p.border),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    children: [
                      for (final (i, invoice) in turn.invoices.take(12).indexed) ...[
                        if (i > 0) Divider(height: 1, color: p.border),
                        Semantics(
                          button: true,
                          label: [
                            invoice.party.name,
                            invoice.title,
                            tr('{amount} still to pay', {'amount': Fmt.paisa(invoice.amountDuePaisa)}),
                            if (invoice.isOverdue) tr('Overdue'),
                          ].join(', '),
                          excludeSemantics: true,
                          child: InkWell(
                            onTap: () => onOpen(invoice),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 56),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(invoice.party.name,
                                              style: TextStyle(color: p.text, fontWeight: BizType.bold)),
                                          Text(
                                            invoice.isOverdue
                                                ? '${invoice.title} · ${tr('Overdue')}'
                                                : '${invoice.title} · ${Fmt.when(invoice.date)}',
                                            style: TextStyle(
                                              color: invoice.isOverdue ? p.error : p.muted,
                                              fontSize: BizType.readable,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(Fmt.paisa(invoice.amountDuePaisa),
                                        style: TextStyle(color: p.text, fontWeight: BizType.heavy)),
                                    const SizedBox(width: 4),
                                    BizIcon(BizIcons.arrow, color: p.muted, size: 18),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (turn.invoices.length > 12)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      tr('{count} more in Invoices.', {'count': '${turn.invoices.length - 12}'}),
                      style: TextStyle(color: p.muted, fontSize: BizType.readable),
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: BizTextButton(label: tr('Read aloud'), icon: BizIcons.speaker, onPressed: onReadAloud),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14, left: 40),
    child: Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 310),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: context.palette.teal,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(5),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(16),
          ),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: BizType.readable,
            height: 1.5,
          ),
        ),
      ),
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, required this.label, required this.onTap});

  final BizIcons icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      child: Material(
        color: Colors.white,
        shape: StadiumBorder(
          side: BorderSide(
            color: p.highContrast ? p.border : const Color(0xFFA9CFCE),
          ),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: const StadiumBorder(),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BizIcon(icon, size: 17, color: p.teal),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: p.teal,
                        fontWeight: BizType.semibold,
                        fontSize: BizType.readable,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Processing extends StatelessWidget {
  const _Processing();

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final still = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      liveRegion: true,
      label: tr('Understanding your request'),
      child: Padding(
        padding: const EdgeInsets.only(left: 44, bottom: 14),
        child: Row(
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: still
                    ? _dot(p.teal)
                    : TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: Duration(milliseconds: 500 + i * 200),
                        builder: (_, v, child) => Transform.translate(
                          offset: Offset(0, -5 * v),
                          child: Opacity(opacity: 1 - 0.6 * v, child: child),
                        ),
                        child: _dot(p.teal),
                      ),
              ),
            const SizedBox(width: 4),
            ExcludeSemantics(
              child: Text(
                tr('Understanding your request'),
                style: TextStyle(color: p.muted, fontSize: BizType.readable),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dot(Color color) => Container(
    width: 6,
    height: 6,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    required this.turn,
    required this.simple,
    required this.voice,
    required this.onReadAloud,
    required this.onConfirm,
    required this.onEdit,
    required this.onCancel,
    required this.onInsights,
  });

  final _DraftTurn turn;

  final bool simple;
  final bool voice;
  final VoidCallback onReadAloud;
  final VoidCallback onConfirm;
  final VoidCallback onEdit;
  final VoidCallback onCancel;
  final VoidCallback onInsights;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final d = turn.draft;
    final kind = _kindOf(d);
    final done = turn.status == _DraftStatus.confirmed;
    if (turn.status == _DraftStatus.cancelled) {
      return _AssistantBubble(
        text: tr(
          'Okay, I didn’t save that. Tell me again whenever you’re ready.',
        ),
      );
    }
    final rows = <(String, String)>[
      if (d.quantity != null) ...[
        (tr('Product'), d.description.replaceFirst(RegExp(r'^.* × '), '')),
        (tr('Quantity'), d.description.replaceFirst(RegExp(r' × .*$'), '')),
        (
          '${d.type == TransactionType.sale ? tr('Price') : tr('Cost')} ${d.unit == null || d.unit == 'pcs' ? tr('each') : tr('per {unit}', {'unit': tr(d.unit!)})}',
          Fmt.rs(d.unitPrice ?? 0),
        ),
        (tr('Paid by'), tr(d.paymentMethod ?? 'Cash')),
      ] else ...[
        (tr('Description'), d.description),
        (tr('Category'), tr(d.category)),
      ],
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BubbleBox(
                  text: simple
                      ? tr('Check this {kind}.', {'kind': kind})
                      : tr('Please check the details of this {kind}.', {
                          'kind': kind,
                        }),
                ),
                if (voice)
                  BizTextButton(
                    label: tr('Read {kind} details aloud', {'kind': kind}),
                    icon: BizIcons.speaker,
                    onPressed: onReadAloud,
                  ),
                const SizedBox(height: 8),
                BizCard(
                  borderColor: done ? const Color(0xFF9CC9AD) : p.border,
                  padding: const EdgeInsets.all(14),
                  child: Semantics(
                    liveRegion: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            IconTile(
                              icon: done
                                  ? BizIcons.check
                                  : BizIcons.transactions,
                              background: done ? p.successLight : p.tealLight,
                              foreground: done ? p.success : p.teal,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    done
                                        ? tr('{kind} recorded', {
                                            'kind': kind,
                                          }).toUpperCase()
                                        : tr('{kind} preview', {
                                            'kind': kind,
                                          }).toUpperCase(),
                                    style: TextStyle(
                                      color: p.teal,
                                      fontWeight: BizType.heavy,
                                      fontSize: BizType.readable,
                                      letterSpacing: 0.7,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    done
                                        ? (turn.waiting
                                              ? tr(
                                                  'Saved on this phone · sent when online',
                                                )
                                              : tr('Added successfully'))
                                        : tr('Confirm this {kind}', {
                                            'kind': kind,
                                          }),
                                    style: TextStyle(
                                      fontWeight: BizType.bold,
                                      fontSize: BizType.readable,
                                      color: p.text,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Divider(height: 1, color: p.border),
                        const SizedBox(height: 8),
                        for (final (label, value) in rows)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 7,
                              horizontal: 2,
                            ),
                            child: Row(
                              children: [
                                Text(
                                  label,
                                  style: TextStyle(
                                    color: p.muted,
                                    fontSize: BizType.readable,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    value,
                                    textAlign: TextAlign.right,
                                    style: TextStyle(
                                      fontWeight: BizType.bold,
                                      fontSize: BizType.readable,
                                      color: p.text,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 4),
                        Divider(height: 1, color: p.border),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(2, 12, 2, 12),
                          child: Row(
                            children: [
                              Text(
                                tr('Total'),
                                style: TextStyle(color: p.muted, fontSize: 15),
                              ),
                              const Spacer(),
                              Text(
                                Fmt.rs(d.amount),
                                style: TextStyle(
                                  color: p.teal,
                                  fontWeight: BizType.bold,
                                  fontSize: 18,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (done)
                          BizButton(
                            label: tr('View updated insights'),
                            trailingIcon: BizIcons.arrow,
                            style: BizButtonStyle.secondary,
                            expand: true,
                            onPressed: onInsights,
                          )
                        else ...[
                          Row(
                            children: [
                              Expanded(
                                child: BizButton(
                                  label: tr('Edit'),
                                  icon: BizIcons.edit,
                                  style: BizButtonStyle.secondary,
                                  expand: true,
                                  onPressed: onEdit,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: BizButton(
                                  label: tr('Confirm'),
                                  icon: BizIcons.check,
                                  expand: true,
                                  onPressed: onConfirm,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          BizButton(
                            label: tr('Cancel'),
                            style: BizButtonStyle.danger,
                            expand: true,
                            onPressed: onCancel,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// White assistant speech bubble.
class _BubbleBox extends StatelessWidget {
  const _BubbleBox({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      constraints: const BoxConstraints(maxWidth: 310),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: p.border),
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(5),
          topRight: Radius.circular(16),
          bottomLeft: Radius.circular(16),
          bottomRight: Radius.circular(16),
        ),
        boxShadow: p.shadowSoft,
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: BizType.readable,
          height: 1.5,
          color: p.text,
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.listening,
    required this.voice,
    required this.seconds,
    required this.realVoice,
    required this.language,
    required this.onDone,
    required this.onStop,
    required this.controller,
    required this.onMic,
    required this.onCancelVoice,
    required this.onUseSample,
    required this.sample,
    required this.onSend,
  });

  final bool listening;
  final _Voice voice;
  final int seconds;

  /// The phone turns speech into text itself; otherwise the mic shows a demo.
  final bool realVoice;
  final String language;
  final VoidCallback onDone;
  final VoidCallback onStop;
  final TextEditingController controller;
  final VoidCallback onMic;
  final VoidCallback onCancelVoice;
  final VoidCallback onUseSample;
  final String sample;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    // The floating nav bar sits under this (extendBody), and the round
    // accessibility button floats to the right of it, so leave room for
    // both.
    final navInset = MediaQuery.paddingOf(context).bottom;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 11, 14, 9 + navInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (voice != _Voice.idle)
              _ListeningPanel(
                working: voice == _Voice.working,
                seconds: seconds,
                language: language,
                onDone: onDone,
                onCancel: onStop,
              )
            else if (listening)
              _VoicePanel(
                onCancel: onCancelVoice,
                onUseSample: onUseSample,
                sample: sample,
              )
            else
              Padding(
                padding: EdgeInsets.zero,
                child: Row(
                  children: [
                    Semantics(
                      button: true,
                      label: realVoice ? tr('Speak to the assistant') : tr('Open voice input demo'),
                      onTap: onMic,
                      excludeSemantics: true,
                      child: Material(
                        color: p.teal,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: onMic,
                          borderRadius: BorderRadius.circular(14),
                          child: const SizedBox.square(
                            dimension: 48,
                            child: Center(
                              child: BizIcon(BizIcons.mic, color: Colors.white),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: controller,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => onSend(),
                        decoration: InputDecoration(
                          hintText: tr('Type a message…'),
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 14,
                          ),
                        ),
                        style: TextStyle(color: p.text, fontSize: BizType.body),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: tr('Send message'),
                      onTap: onSend,
                      excludeSemantics: true,
                      child: Material(
                        color: p.tealLight,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: onSend,
                          borderRadius: BorderRadius.circular(14),
                          child: SizedBox.square(
                            dimension: 48,
                            child: Center(
                              child: BizIcon(BizIcons.send, color: p.teal),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 7),
            Padding(
              padding: EdgeInsets.zero,
              child: Text(
                tr(
                  'AI can make mistakes. Review business details before confirming.',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Simplified's mic: one big round button in the middle. Tap to speak, tap again when
/// done; the small button beside it stops listening, or opens a box to type in.
class _BigMic extends StatelessWidget {
  const _BigMic({
    required this.demo,
    required this.voice,
    required this.seconds,
    required this.realVoice,
    required this.language,
    required this.typing,
    required this.onMic,
    required this.onDone,
    required this.onStop,
    required this.onType,
    required this.onCancelDemo,
    required this.sample,
    required this.onUseSample,
    required this.controller,
    required this.onSend,
  });

  static const size = 88.0;

  /// The "voice input is coming" panel, where the phone can't do speech to text (web).
  final bool demo;
  final _Voice voice;
  final int seconds;
  final bool realVoice;
  final String language;
  final bool typing;
  final VoidCallback onMic;
  final VoidCallback onDone;
  final VoidCallback onStop;
  final VoidCallback onType;
  final VoidCallback onCancelDemo;
  final String sample;
  final VoidCallback onUseSample;
  final TextEditingController controller;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final still = MediaQuery.disableAnimationsOf(context);
    final listening = voice == _Voice.listening;
    final working = voice == _Voice.working;

    final (String label, String status) = switch (voice) {
      _Voice.listening => (
          tr('Done speaking'),
          tr('Listening in {language}… Tap the button when you’re done. {seconds} s', {
            'language': language,
            'seconds': '$seconds',
          }),
        ),
      _Voice.working => (tr('Working out what you said…'), tr('Working out what you said…')),
      _Voice.idle => (
          realVoice ? tr('Speak to the assistant') : tr('Open voice input demo'),
          tr('Tap to speak'),
        ),
    };

    final circle = Semantics(
      button: !working,
      label: label,
      onTap: working ? null : (listening ? onDone : onMic),
      excludeSemantics: true,
      child: Material(
        color: listening ? p.error : p.teal,
        shape: const CircleBorder(),
        elevation: 6,
        shadowColor: const Color(0x55071A23),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: working ? null : (listening ? onDone : onMic),
          child: SizedBox.square(
            dimension: size,
            child: Center(
              child: working && !still
                  ? const SizedBox.square(
                      dimension: 34,
                      child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white),
                    )
                  : BizIcon(listening ? BizIcons.check : BizIcons.mic, color: Colors.white, size: 40),
            ),
          ),
        ),
      ),
    );

    // Beside the big button: stop while listening, else the box to type in.
    final Widget side = listening
        ? BizIconButton(icon: BizIcons.close, label: tr('Stop listening'), size: 54, onPressed: onStop)
        : working
        ? const SizedBox.shrink()
        : Tooltip(
            message: typing ? tr('Close the typing box') : tr('Type instead'),
            child: Semantics(
              button: true,
              label: typing ? tr('Close the typing box') : tr('Type instead'),
              onTap: onType,
              excludeSemantics: true,
              child: Material(
                color: typing ? p.tealLight : Colors.white,
                shape: CircleBorder(side: BorderSide(color: p.border)),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onType,
                  child: SizedBox.square(
                    dimension: 54,
                    child: Icon(typing ? Icons.keyboard_hide_outlined : Icons.keyboard_outlined, color: p.text),
                  ),
                ),
              ),
            ),
          );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 10, 14, 10 + MediaQuery.paddingOf(context).bottom),
        child: demo
            ? _VoicePanel(onCancel: onCancelDemo, onUseSample: onUseSample, sample: sample)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (typing && voice == _Voice.idle) ...[
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: controller,
                            autofocus: true,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => onSend(),
                            decoration: InputDecoration(
                              hintText: tr('Type a message…'),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
                            ),
                            style: TextStyle(color: p.text, fontSize: BizType.body),
                          ),
                        ),
                        const SizedBox(width: 8),
                        BizIconButton(icon: BizIcons.send, label: tr('Send message'), onPressed: onSend),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(child: Align(alignment: Alignment.centerLeft, child: side)),
                      circle,
                      const Expanded(child: SizedBox.shrink()),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Semantics(
                    liveRegion: working,
                    child: Text(
                      status,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: listening ? p.text : p.muted,
                        fontSize: BizType.readable,
                        fontWeight: listening ? BizType.bold : null,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Listening to the owner (the phone records), then working out what they said.
class _ListeningPanel extends StatelessWidget {
  const _ListeningPanel({
    required this.working,
    required this.seconds,
    required this.language,
    required this.onDone,
    required this.onCancel,
  });

  final bool working;
  final int seconds;
  final String language;
  final VoidCallback onDone;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final still = MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          Row(
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: working ? p.teal : p.error,
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: working ? p.tealLight : p.errorLight, spreadRadius: 7)],
                  ),
                  child: Center(
                    child: working && !still
                        ? const SizedBox.square(
                            dimension: 22,
                            child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                          )
                        : const BizIcon(BizIcons.mic, color: Colors.white),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Semantics(
                  // Only the change to "working" is read out; the seconds are not.
                  liveRegion: working,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        working ? tr('Working out what you said…') : tr('Listening in {language}…', {'language': language}),
                        style: TextStyle(fontWeight: BizType.bold, color: p.text),
                      ),
                      if (!working)
                        ExcludeSemantics(
                          child: Text(
                            tr('Say what you sold or bought, then tap Done. {seconds} s', {'seconds': '$seconds'}),
                            style: TextStyle(color: p.muted, fontSize: BizType.readable),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (!working)
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 56),
                    child: BizButton(
                      label: tr('Stop'),
                      icon: BizIcons.close,
                      style: BizButtonStyle.secondary,
                      expand: true,
                      onPressed: onCancel,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 3,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 56),
                    child: BizButton(
                      label: tr('Done'),
                      icon: BizIcons.check,
                      expand: true,
                      onPressed: onDone,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Several items from one sentence: each one checked, the ones that can't be recorded
/// saying why, and one button that records the rest.
class _ItemsCard extends StatelessWidget {
  const _ItemsCard({
    required this.turn,
    required this.voice,
    required this.onReadAloud,
    required this.onConfirm,
    required this.onEdit,
    required this.onCancel,
  });

  final _ItemsTurn turn;
  final bool voice;
  final VoidCallback onReadAloud;
  final VoidCallback onConfirm;
  final void Function(int index) onEdit;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final reply = turn.reply;
    if (turn.status == _DraftStatus.cancelled) {
      return _AssistantBubble(text: tr('Okay, I didn’t save that. Tell me again whenever you’re ready.'));
    }
    final done = turn.status == _DraftStatus.confirmed;
    final sale = reply.type == TransactionType.sale;
    final count = turn.drafts.length;
    final problems = reply.problems;
    final intro = count == 0
        ? tr('I couldn’t record any of these. Fix them and say it again:')
        : problems.isEmpty
        ? tr('Please check these {count} items.', {'count': '$count'})
        : tr('I can record {count} of these. The others need fixing first.', {'count': '$count'});
    TextStyle label = TextStyle(color: p.text, fontSize: BizType.readable, fontWeight: BizType.bold);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AssistantAvatar(),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _BubbleBox(text: intro),
                if (voice)
                  BizTextButton(label: tr('Read these items aloud'), icon: BizIcons.speaker, onPressed: onReadAloud),
                const SizedBox(height: 8),
                BizCard(
                  borderColor: done ? const Color(0xFF9CC9AD) : p.border,
                  padding: const EdgeInsets.all(14),
                  child: Semantics(
                    liveRegion: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          (done
                                  ? tr('{count} records saved', {'count': '$count'})
                                  : sale
                                  ? tr('Sale of {count} items', {'count': '$count'})
                                  : tr('{count} purchases and expenses', {'count': '$count'}))
                              .toUpperCase(),
                          style: TextStyle(color: p.teal, fontWeight: BizType.heavy, fontSize: BizType.readable, letterSpacing: 0.7),
                        ),
                        if (done && turn.waiting)
                          Text(tr('Saved on this phone · sent when online'), style: TextStyle(color: p.muted, fontSize: BizType.readable)),
                        const SizedBox(height: 8),
                        for (var i = 0; i < turn.drafts.length; i++) ...[
                          Divider(height: 1, color: p.border),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                BizIcon(BizIcons.check, color: p.success, size: 20),
                                const SizedBox(width: 8),
                                Expanded(child: Text(turn.drafts[i].description, style: label)),
                                Text(Fmt.rs(turn.drafts[i].amount), style: label),
                                if (!done)
                                  BizIconButton(
                                    icon: BizIcons.edit,
                                    label: tr('Edit {what}', {'what': turn.drafts[i].description}),
                                    onPressed: () => onEdit(i),
                                  ),
                              ],
                            ),
                          ),
                        ],
                        for (final problem in problems) ...[
                          Divider(height: 1, color: p.border),
                          Semantics(
                            container: true,
                            label: tr('Not added: {what}', {'what': problem.problem!}),
                            excludeSemantics: true,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  BizIcon(BizIcons.close, color: p.error, size: 20),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(problem.problem!, style: TextStyle(color: p.error, fontSize: BizType.readable, height: 1.4)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        if (count > 0) ...[
                          Divider(height: 1, color: p.border),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(2, 12, 2, 8),
                            child: Row(
                              children: [
                                Text(tr('Total'), style: TextStyle(color: p.muted, fontSize: 15)),
                                const Spacer(),
                                Text(
                                  Fmt.rs(turn.total),
                                  style: TextStyle(color: p.teal, fontWeight: BizType.bold, fontSize: 18),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            tr('Paid by {method}', {'method': tr(turn.drafts.first.paymentMethod ?? 'Cash')}),
                            style: TextStyle(color: p.muted, fontSize: BizType.readable),
                          ),
                        ],
                        if (reply.note != null) ...[
                          const SizedBox(height: 8),
                          Text(reply.note!, style: TextStyle(color: p.yellowText, fontSize: BizType.readable, height: 1.4)),
                        ],
                        if (!done && count > 0) ...[
                          const SizedBox(height: 12),
                          BizButton(
                            label: count == 1 ? tr('Record 1 item') : tr('Record {count} items', {'count': '$count'}),
                            icon: BizIcons.check,
                            expand: true,
                            onPressed: onConfirm,
                          ),
                          const SizedBox(height: 8),
                          BizButton(label: tr('Cancel'), style: BizButtonStyle.danger, expand: true, onPressed: onCancel),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VoicePanel extends StatelessWidget {
  const _VoicePanel({
    required this.onCancel,
    required this.onUseSample,
    required this.sample,
  });

  final String sample;

  final VoidCallback onCancel;
  final VoidCallback onUseSample;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    const heights = <double>[
      8.0,
      8,
      21,
      14,
      26,
      21,
      8,
      14,
      21,
      26,
      8,
      21,
      14,
      8,
      26,
      14,
    ];
    return Semantics(
      liveRegion: true,
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: p.error,
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: p.errorLight, spreadRadius: 7)],
                ),
                child: const Center(
                  child: BizIcon(BizIcons.mic, color: Colors.white),
                ),
              ),
              const SizedBox(width: 16),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('Voice input is coming'),
                      style: TextStyle(fontWeight: BizType.bold, color: p.text),
                    ),
                    Text(
                      tr('No microphone yet. Try saying: “{sample}”', {
                        'sample': sample,
                      }),
                      style: TextStyle(
                        color: p.muted,
                        fontSize: BizType.readable,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          ExcludeSemantics(
            child: SizedBox(
              height: 46,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final h in heights)
                    Container(
                      width: 3,
                      height: h,
                      margin: const EdgeInsets.symmetric(horizontal: 1.5),
                      decoration: BoxDecoration(
                        color: p.teal,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.zero,
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: BizButton(
                    label: tr('Cancel'),
                    icon: BizIcons.close,
                    style: BizButtonStyle.secondary,
                    expand: true,
                    onPressed: onCancel,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 3,
                  child: BizButton(
                    label: tr('Try it'),
                    icon: BizIcons.check,
                    expand: true,
                    onPressed: onUseSample,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
