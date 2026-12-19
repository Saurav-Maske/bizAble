import 'package:material_ui/material_ui.dart';

import '../features/assistant/assistant_screen.dart';
import '../features/home/home_screen.dart';
import '../features/inventory/inventory_screen.dart';
import '../features/notifications/notifications_screen.dart';
import '../features/profile/profile_screen.dart';
import '../features/transactions/transactions_screen.dart';
import '../l10n/l10n.dart';
import '../ui/biz_icon.dart';
import '../ui/widgets.dart';
import 'app_state.dart';
import 'biz_able_theme.dart';
import 'biz_scaffold.dart';
import 'format.dart';

/// Simplified: one page and no bar. Four boxes at the top (Overview, Sales & Purchases,
/// Inventory, Profile), the conversation with the assistant under them, and one big
/// button in the middle at the bottom that opens the mic. The numbers are in Overview
/// only.
class SimpleShell extends StatefulWidget {
  const SimpleShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<SimpleShell> createState() => _SimpleShellState();
}

class _SimpleShellState extends State<SimpleShell> {
  AppState get app => widget.appState;

  /// The page a box (or a "View all" inside one) opened; another one replaces it.
  MainTab? _open;

  /// The tab last seen, so only a change asks for a page.
  late MainTab _seen = app.tab;

  @override
  void initState() {
    super.initState();
    app.addListener(_tabChanged);
    app.speechInput.prepare();
  }

  @override
  void dispose() {
    app.removeListener(_tabChanged);
    super.dispose();
  }

  /// A page asked for another one ("View all" on Overview, a low-stock notification).
  void _tabChanged() {
    final tab = app.tab;
    if (tab == _seen) return;
    _seen = tab;
    if (!mounted || tab == _open || tab == MainTab.assistant || tab == MainTab.home) return;
    _show(tab);
  }

  Future<void> _show(MainTab tab) async {
    final navigator = Navigator.of(context);
    // Back to this page first: one page open at a time, like the tabs were.
    navigator.popUntil((route) => route.isFirst);
    _open = tab;
    app.speech.stop();
    await navigator.push(MaterialPageRoute<void>(builder: (_) => SimplePage(appState: app, tab: tab)));
    if (!mounted || _open != tab) return;
    _open = null;
    app.backToConversation();
    _seen = app.tab;
  }

  @override
  Widget build(BuildContext context) {
    return BizScaffold(
      appState: app,
      summary: tr(
        'Home. Tap the big button at the bottom and say what you sold or bought. '
        'Above the conversation: Overview, Sales & Purchases, Inventory and Profile.',
      ),
      body: AssistantScreen(
        appState: app,
        bigMic: true,
        header: Column(
          children: [
            SimpleTopBar(appState: app),
            SimpleBoxes(appState: app, onOpen: _show),
          ],
        ),
      ),
    );
  }
}

/// A box's page in Simplified, with a way back to the conversation.
class SimplePage extends StatelessWidget {
  const SimplePage({super.key, required this.appState, required this.tab});

  final AppState appState;
  final MainTab tab;

  @override
  Widget build(BuildContext context) {
    void back() => Navigator.of(context).maybePop();
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) => BizScaffold(
        appState: appState,
        summary: switch (tab) {
          MainTab.home => tr('Overview. Your profit, sales and expenses, stock alerts and quick actions.'),
          MainTab.transactions => tr('Sales and purchases. Everything you sold, bought and paid for.'),
          MainTab.inventory => tr('Inventory. Your products and how many are left.'),
          _ => tr('Profile. Open accessibility settings, business insights, or import and export your data.'),
        },
        body: switch (tab) {
          MainTab.home => HomeScreen(appState: appState, onBack: back),
          MainTab.transactions => TransactionsScreen(appState: appState, onBack: back),
          MainTab.inventory => InventoryScreen(appState: appState, onBack: back),
          _ => ProfileScreen(appState: appState, onBack: back),
        },
      ),
    );
  }
}

/// The shop's name, the accessibility settings and the bell.
class SimpleTopBar extends StatelessWidget {
  const SimpleTopBar({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final low = appState.lowStockProducts;
    return ColoredBox(
      color: p.teal,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 14, 10),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    appState.connected ? appState.business.name : tr('Sample business'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: BizType.bold),
                  ),
                ),
              ),
              BizIconButton(
                icon: BizIcons.accessibility,
                label: tr('Open accessibility quick settings'),
                light: true,
                onPressed: () => showAccessibilitySheet(context, appState),
              ),
              const SizedBox(width: 8),
              BizIconButton(
                icon: BizIcons.bell,
                label: tr('Notifications'),
                light: true,
                badge: appState.connected ? appState.unreadNotifications > 0 : low.isNotEmpty,
                onPressed: () => appState.connected
                    ? openNotifications(context, appState)
                    : ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            low.isEmpty
                                ? tr('No new notifications.')
                                : plural(low.length, '{n} product is running low.', '{n} products are running low.'),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Overview, Sales & Purchases, Inventory and Profile: four big boxes, two by two.
/// Overview alone shows a number (today's sales); its page has the rest.
class SimpleBoxes extends StatelessWidget {
  const SimpleBoxes({super.key, required this.appState, required this.onOpen});

  final AppState appState;
  final ValueChanged<MainTab> onOpen;

  @override
  Widget build(BuildContext context) {
    final today = appState.metrics.todayTotals;
    final low = appState.lowStockProducts.length;
    Widget box(MainTab tab, BizIcons icon, String label, {String? value, String? spoken, bool alert = false}) =>
        Expanded(
          child: SimpleBox(
            icon: icon,
            label: label,
            value: value,
            semanticLabel: spoken,
            alert: alert,
            onTap: () => onOpen(tab),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                box(
                  MainTab.home,
                  BizIcons.chart,
                  tr('Overview'),
                  value: Fmt.rs(today.sales),
                  spoken: tr('Overview. Today’s sales {amount}.', {'amount': Fmt.spokenRs(today.sales)}),
                ),
                const SizedBox(width: 10),
                box(MainTab.transactions, BizIcons.transactions, tr('Sales & Purchases')),
              ],
            ),
          ),
          const SizedBox(height: 10),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                box(
                  MainTab.inventory,
                  BizIcons.box,
                  tr('Inventory'),
                  alert: low > 0,
                  spoken: low > 0
                      ? '${tr('Inventory')}. ${plural(low, '{n} product is running low.', '{n} products are running low.')}'
                      : null,
                ),
                const SizedBox(width: 10),
                box(MainTab.profile, BizIcons.profile, tr('Profile')),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SimpleBox extends StatelessWidget {
  const SimpleBox({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.value,
    this.semanticLabel,
    this.alert = false,
  });

  final BizIcons icon;
  final String label;
  final VoidCallback onTap;

  /// Overview's number: the only one on this page.
  final String? value;
  final String? semanticLabel;

  /// A dot, for products running low: words say it to screen readers.
  final bool alert;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      button: true,
      label: semanticLabel ?? label,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.highContrast ? p.text : p.border, width: p.highContrast ? 1.5 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 76),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(color: p.tealLight, borderRadius: BorderRadius.circular(13)),
                        child: Center(child: BizIcon(icon, color: p.teal, size: 24)),
                      ),
                      if (alert)
                        Positioned(
                          right: -3,
                          top: -3,
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: p.error,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 2),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: TextStyle(fontWeight: BizType.bold, fontSize: BizType.body, color: p.text),
                        ),
                        if (value != null)
                          Text(
                            value!,
                            style: TextStyle(color: p.muted, fontSize: BizType.readable, fontWeight: BizType.semibold),
                          ),
                      ],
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
