import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../app/biz_able_theme.dart';
import '../../app/biz_scaffold.dart';
import '../../app/format.dart';
import '../../domain/business_metrics.dart';
import '../../domain/business_transaction.dart';
import '../../ui/feedback.dart';
import '../../ui/biz_icon.dart';
import '../../ui/transaction_form_sheet.dart';
import '../../ui/transaction_row.dart';
import '../../ui/widgets.dart';
import '../invoices/invoices_screen.dart' show openSell;
import '../purchases/buy_screen.dart' show openBuy;
import '../../l10n/l10n.dart';

enum _Kind { all, sales, purchases }

enum _Period {
  all('All time'),
  today('Today'),
  week('Last 7 days'),
  month('This month');

  const _Period(this.label);

  final String label;
}

class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({super.key, required this.appState, this.onBack});

  final AppState appState;

  /// Simplified opens this page from a box on its home: a way back to it.
  final VoidCallback? onBack;

  @override
  State<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends State<TransactionsScreen> {
  _Kind _kind = _Kind.all;
  _Period _period = _Period.all;
  String _query = '';

  AppState get app => widget.appState;

  bool _matches(BusinessTransaction t, DateTime today) {
    if (_kind == _Kind.sales && t.type != TransactionType.sale) return false;
    if (_kind == _Kind.purchases && t.type != TransactionType.expense) {
      return false;
    }
    final since = switch (_period) {
      _Period.all => null,
      _Period.today => today,
      _Period.week => today.subtract(const Duration(days: 6)),
      _Period.month => BizCalendar.monthStart(today),
    };
    if (since != null && t.occurredAt.isBefore(since)) return false;
    final q = _query.trim().toLowerCase();
    return q.isEmpty ||
        t.description.toLowerCase().contains(q) ||
        t.category.toLowerCase().contains(q);
  }

  Future<void> _open(BusinessTransaction t) async {
    final delete = await showRecordDetails(context, t);
    if (delete != true || !mounted) return;
    final sure = await confirmDelete(context, t);
    if (sure != true || !mounted) return;
    await attempt(context, () => app.deleteTransaction(t), done: tr('{description} deleted.', {'description': t.description}));
  }

  /// A sale (an invoice when it can be), stock bought, or an expense.
  Future<void> _add() async {
    final kind = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const BizIcon(BizIcons.plus),
                title: Text(tr('Sale')),
                minTileHeight: 56,
                onTap: () => Navigator.of(sheet).pop('sale'),
              ),
              ListTile(
                leading: const BizIcon(BizIcons.box),
                title: Text(tr('Buy stock')),
                minTileHeight: 56,
                onTap: () => Navigator.of(sheet).pop('stock'),
              ),
              ListTile(
                leading: const BizIcon(BizIcons.minus),
                title: Text(tr('Expense')),
                minTileHeight: 56,
                onTap: () => Navigator.of(sheet).pop('expense'),
              ),
            ],
          ),
        ),
      ),
    );
    if (kind == null || !mounted) return;
    if (kind == 'sale') return openSell(context, app);
    if (kind == 'stock') return openBuy(context, app);
    final draft = await showTransactionForm(context, appState: app, type: TransactionType.expense);
    if (draft == null || !mounted) return;
    await saveRecord(context, app, draft);
  }

  Future<void> _chooseFilter() async {
    final chosen = await showModalBottomSheet<_Period>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Eyebrow(tr('Show records from')),
              ),
            ),
            RadioGroup<_Period>(
              groupValue: _period,
              onChanged: (value) => Navigator.of(sheet).pop(value),
              child: Column(
                children: [
                  for (final period in _Period.values)
                    RadioListTile<_Period>(
                      value: period,
                      title: Text(tr(period.label)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (chosen != null) setState(() => _period = chosen);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final m = app.metrics;
    final today = m.today;
    final visible = app.transactions.where((t) => _matches(t, today)).toList();

    // Flatten into day headers + rows for a lazy list.
    final items = <Object>[];
    DateTime? currentDay;
    for (final t in visible) {
      final day = DateTime(
        t.occurredAt.year,
        t.occurredAt.month,
        t.occurredAt.day,
      );
      if (day != currentDay) {
        currentDay = day;
        items.add(day);
      }
      items.add(t);
    }

    final header = <Widget>[
      SearchRow(
        hint: tr('Search sales and purchases'),
        onChanged: (value) => setState(() => _query = value),
        onFilter: _chooseFilter,
        filterLabel: tr('Filter records by date. Showing {period}.', {'period': tr(_period.label)}),
        filterActive: _period != _Period.all,
      ),
      SizedBox(height: 14),
      Segmented<_Kind>(
        label: tr('Show'),
        options: [
          (_Kind.all, tr('All')),
          (_Kind.sales, tr('Sales')),
          (_Kind.purchases, tr('Purchases')),
        ],
        selected: _kind,
        onChanged: (kind) => setState(() => _kind = kind),
      ),
      const SizedBox(height: 14),
      if (!app.simple) _WeekSummary(metrics: m),
      if (visible.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 24),
          child: BizCard(
            padding: const EdgeInsets.all(BizSpacing.page),
            child: Column(
              children: [
                BizIcon(BizIcons.search, size: 32, color: p.muted),
                const SizedBox(height: 8),
                Text(
                  tr('No matching records'),
                  style: TextStyle(color: p.text, fontWeight: BizType.bold),
                ),
                Text(
                  tr('Try a different search or filter.'),
                  style: TextStyle(color: p.muted),
                ),
              ],
            ),
          ),
        ),
    ];

    return Column(
      children: [
        PageHeader(
          title: tr('Sales & Purchases'),
          onBack: widget.onBack,
          actions: [
            BizButton(
              label: tr('Add'),
              icon: BizIcons.plus,
              semanticLabel: tr('Add a sale, purchase or expense'),
              onPressed: _add,
            ),
          ],
        ),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(
              BizSpacing.page,
              BizSpacing.page,
              BizSpacing.page,
              scrollBottomPadding(context),
            ),
            itemCount: header.length + items.length,
            itemBuilder: (context, index) {
              if (index < header.length) return header[index];
              final item = items[index - header.length];
              if (item is DateTime) {
                final dayItems = visible.where(
                  (t) =>
                      t.occurredAt.year == item.year &&
                      t.occurredAt.month == item.month &&
                      t.occurredAt.day == item.day,
                );
                var net = 0;
                for (final t in dayItems) {
                  net += t.type == TransactionType.sale ? t.amount : -t.amount;
                }
                final count = dayItems.length;
                return SectionHeading(
                  title: Fmt.dayLabel(item, today),
                  subtitle:
                      plural(count, '{n} record', '{n} records'),
                  // Simplified: the numbers are in Overview.
                  trailing: app.simple ? null : Text(
                    Fmt.signedRs(net, positive: net >= 0),
                    style: TextStyle(
                      color: net >= 0 ? p.success : p.error,
                      fontWeight: BizType.bold,
                      fontSize: BizType.readable,
                    ),
                  ),
                );
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: BizCard(
                  radius: 13,
                  padding: EdgeInsets.zero,
                  child: TransactionRow(
                    transaction: item as BusinessTransaction,
                    onTap: () => _open(item),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _WeekSummary extends StatelessWidget {
  const _WeekSummary({required this.metrics});

  final BusinessMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final week = metrics.thisWeek;
    final change = BusinessMetrics.change(
      metrics.previousWeek.net,
      week.net,
    );
    final days = metrics.lastSevenDays();
    final maxValue = days
        .expand((d) => [d.totals.sales, d.totals.expenses])
        .fold<int>(1, (a, b) => b > a ? b : a);
    double h(int v) => (34 * v / maxValue).clamp(v == 0 ? 0 : 3, 34).toDouble();
    const soft = Color(0xD9FFFFFF);
    return BizCard(
      color: p.teal,
      borderColor: Colors.transparent,
      radius: 16,
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      child: Semantics(
        container: true,
        label:
            tr('This week, money in less money out: {v1}. Sales {v2}, spent {v3}.', {'v1': Fmt.spokenRs(week.net), 'v2': Fmt.spokenRs(week.sales), 'v3': Fmt.spokenRs(week.expenses)}),
        excludeSemantics: true,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    change == null
                        ? tr('This week')
                        : '${tr('This week')} · ${Fmt.change(change)}',
                    style: const TextStyle(color: soft, fontSize: BizType.readable),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    Fmt.rs(week.net),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: BizType.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 12,
                    runSpacing: 2,
                    children: [
                      _legend(p.yellow, tr('Sales {amount}', {'amount': Fmt.rs(week.sales)})),
                      _legend(p.blueStrong, tr('Spent {amount}', {'amount': Fmt.rs(week.expenses)})),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            // Seven days of sales (yellow) and spending (blue), small.
            SizedBox(
              width: 104,
              height: 34,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < days.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(child: _bar(h(days[i].totals.sales), p.yellow)),
                          const SizedBox(width: 1),
                          Expanded(child: _bar(h(days[i].totals.expenses), p.blueStrong)),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bar(double height, Color color) => Container(
    height: height,
    decoration: BoxDecoration(
      color: color,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
    ),
  );

  Widget _legend(Color color, String text) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Flexible(
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: BizType.readable,
          ),
        ),
      ),
    ],
  );
}
