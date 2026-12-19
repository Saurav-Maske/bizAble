import 'package:flutter/services.dart';
import '../../ui/latin_digits.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../app/biz_able_theme.dart';
import '../../app/biz_scaffold.dart';
import '../../app/format.dart';
import '../../domain/product.dart';
import '../../ui/feedback.dart';
import '../../ui/biz_icon.dart';
import '../../ui/widgets.dart';
import '../data/data_screen.dart';
import '../orders/order_sheet.dart';
import '../voice/voice_fill_ui.dart';
import '../voice/voice_form.dart';
import '../../l10n/l10n.dart';

/// Placeholder image tint per product, from the design.
Color productTint(ProductVisual visual) => switch (visual) {
  ProductVisual.bag => const Color(0xFFD4E4DE),
  ProductVisual.sleeve => const Color(0xFFECE3D7),
  ProductVisual.purse => const Color(0xFFE5DBEF),
  ProductVisual.journal => const Color(0xFFE4D6C4),
};

class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key, required this.appState, this.onBack});

  final AppState appState;

  /// Simplified opens this page from a box on its home: a way back to it.
  final VoidCallback? onBack;

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  String _query = '';
  bool _lowOnly = false;

  AppState get app => widget.appState;

  Future<void> _edit(Product? product) async {
    final saved = await showModalBottomSheet<Product>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (_) => _ProductSheet(product: product, appState: app),
    );
    if (saved == null || !mounted) return;
    await attempt(
      context,
      () => app.saveProduct(saved),
      done: tr('{name} saved.', {'name': saved.name}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final low = app.lowStockProducts;
    final q = _query.trim().toLowerCase();
    final products = app.products
        .where((product) => !_lowOnly || product.isLowStock)
        .where((product) => q.isEmpty || product.name.toLowerCase().contains(q))
        .toList();
    final oneColumn = app.simple || app.largeText;

    return Column(
      children: [
        PageHeader(
          title: tr('Inventory'),
          onBack: widget.onBack,
          actions: [
            if (app.connected) ...[
              BizButton(
                label: 'CSV',
                style: BizButtonStyle.small,
                semanticLabel: tr('Import or export products as a CSV file'),
                onPressed: () => openData(context, app),
              ),
              const SizedBox(width: 6),
            ],
            BizButton(
              label: tr('Add'),
              icon: BizIcons.plus,
              semanticLabel: tr('Add a product'),
              onPressed: () => _edit(null),
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              BizSpacing.page,
              BizSpacing.page,
              BizSpacing.page,
              scrollBottomPadding(context),
            ),
            children: [
              SearchRow(
                hint: tr('Search products'),
                onChanged: (value) => setState(() => _query = value),
                onFilter: () => setState(() => _lowOnly = !_lowOnly),
                filterLabel: _lowOnly
                    ? tr('Show all products')
                    : tr('Show only low stock products'),
                filterActive: _lowOnly,
              ),
              if (low.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 14, bottom: 3),
                  child: BizCard(
                    color: p.yellowLight,
                    borderColor: const Color(0xFFEFD58D),
                    radius: 14,
                    padding: const EdgeInsets.all(13),
                    onTap: () => setState(() => _lowOnly = !_lowOnly),
                    child: Semantics(
                      button: true,
                      label:
                          '${plural(low.length, '{n} product is running low.', '{n} products are running low.')} ${_lowOnly ? tr('Showing low stock only. Tap to show all.') : tr('Tap to show them.')}',
                      excludeSemantics: true,
                      child: Row(
                        children: [
                          IconTile(
                            icon: BizIcons.bell,
                            background: p.yellow,
                            foreground: p.yellowText,
                          ),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  plural(low.length, '{n} product is running low', '{n} products are running low'),
                                  style: TextStyle(
                                    fontWeight: BizType.bold,
                                    fontSize: BizType.readable,
                                    color: p.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _lowOnly
                                      ? tr('Showing low stock only.')
                                      : tr('Order from your dealer to avoid missed sales.'),
                                  style: TextStyle(
                                    color: p.muted,
                                    fontSize: BizType.readable,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          BizIcon(
                            BizIcons.arrow,
                            color: p.text,
                            turns: _lowOnly ? 0.25 : 0,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              if (products.isEmpty)
                BizCard(
                  child: Text(
                    app.products.isEmpty
                        ? tr('No products yet. Tap Add to put in what you sell, or bring in a list with CSV.')
                        : tr('No matching products.'),
                    style: TextStyle(color: p.muted),
                  ),
                )
              else
                for (var i = 0; i < products.length; i += oneColumn ? 1 : 2)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 11),
                    child: oneColumn
                        ? _ProductCard(
                            product: products[i],
                            onEdit: () => _edit(products[i]),
                            onOrder: () => openOrder(context, app, products[i]),
                          )
                        : IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: _ProductCard(
                                    product: products[i],
                                    onEdit: () => _edit(products[i]),
                                    onOrder: () => openOrder(context, app, products[i]),
                                  ),
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: i + 1 < products.length
                                      ? _ProductCard(
                                          product: products[i + 1],
                                          onEdit: () => _edit(products[i + 1]),
                                          onOrder: () => openOrder(context, app, products[i + 1]),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ),
                          ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

String _stockWords(Product product) => product.belowZero
    ? tr('Stock shows {stock}: more was sold than counted. Count it and correct it.', {'stock': product.stockLabel})
    : product.tracksStock
    ? '${tr('{stock} in stock', {'stock': product.stockLabel})}, ${product.isLowStock ? tr('low stock') : tr('in stock')}'
    : tr('a service, charged per {unit}', {'unit': tr(product.unit)});

class _ProductCard extends StatelessWidget {
  const _ProductCard({required this.product, required this.onEdit, required this.onOrder});

  final Product product;
  final VoidCallback onEdit;
  final VoidCallback onOrder;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final low = product.isLowStock;
    final stockColor = low ? p.error : p.success;
    return BizCard(
      padding: EdgeInsets.zero,
      shadow: true,
      child: Semantics(
        container: true,
        label:
            '${tr('{name}, sells for {price}', {'name': product.name, 'price': Fmt.spokenRs(product.price)})}'
            '${product.costPrice == null ? '' : tr(', costs {cost}', {'cost': Fmt.spokenRs(product.costPrice!)})}, ${_stockWords(product)}.'
            '${product.onOrder == null ? '' : tr(' {amount} on order.', {'amount': product.amountLabel(product.onOrder!)})}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 96,
              color: productTint(product.visual),
              child: Stack(
                children: [
                  // A picture placeholder: just the icon on the product's colour.
                  Center(child: BizIcon(BizIcons.box, size: 36, color: p.teal)),
                  Positioned(
                    top: 4,
                    right: 4,
                    child: Semantics(
                      button: true,
                      label: tr('Edit {name}', {'name': product.name}),
                      onTap: onEdit,
                      excludeSemantics: true,
                      child: InkWell(
                        onTap: onEdit,
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox.square(
                          dimension: 44,
                          child: Center(
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.9),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Center(
                                child: BizIcon(
                                  BizIcons.edit,
                                  size: 17,
                                  color: p.teal,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      product.name,
                      style: TextStyle(
                        fontWeight: BizType.bold,
                        fontSize: BizType.readable,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      // Simplified: the selling price only.
                      product.costPrice == null || p.simple
                          ? tr('Sells {price} {per}', {'price': Fmt.rs(product.price), 'per': product.perUnit})
                          : tr('Sells {price} · costs {cost}', {'price': Fmt.rs(product.price), 'cost': Fmt.rs(product.costPrice!)}),
                      style: TextStyle(
                        color: p.muted,
                        fontSize: BizType.readable,
                      ),
                    ),
                    if (product.margin != null && !p.simple)
                      Text(
                        tr('Profit {v1} {perUnit}', {'v1': Fmt.rs(product.margin!), 'perUnit': product.perUnit}),
                        style: TextStyle(
                          color: product.margin! >= 0 ? p.success : p.error,
                          fontSize: BizType.readable,
                          fontWeight: BizType.semibold,
                        ),
                      ),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: stockColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            product.belowZero
                                ? tr('Shows {stock} · Count again', {'stock': product.stockLabel})
                                : product.tracksStock
                                ? '${tr('{stock} in stock', {'stock': product.stockLabel})} · ${low ? tr('Low stock') : tr('In stock')}'
                                : tr('Service · per {unit}', {'unit': tr(product.unit)}),
                            style: TextStyle(
                              color: stockColor,
                              fontSize: BizType.readable,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (product.onOrder != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          tr('{v1} ordered', {'v1': product.amountLabel(product.onOrder!)}),
                          style: TextStyle(color: p.muted, fontSize: BizType.readable),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (product.tracksStock && (low || product.suggestedOrder != null))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: BizButton(
                  label: product.suggestedOrder != null
                      ? tr('Order {amount}', {'amount': product.amountLabel(product.suggestedOrder!)})
                      : tr('Order more'),
                  icon: BizIcons.plus,
                  style: BizButtonStyle.small,
                  expand: true,
                  semanticLabel: tr('Order more {name} from a dealer', {'name': product.name}),
                  onPressed: onOrder,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Add a product, or change a product's price and stock.
class _ProductSheet extends StatefulWidget {
  const _ProductSheet({required this.product, required this.appState});

  final Product? product;
  final AppState appState;

  @override
  State<_ProductSheet> createState() => _ProductSheetState();
}

class _ProductSheetState extends State<_ProductSheet> with VoiceFill<_ProductSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _price;
  late final TextEditingController _cost;
  late final TextEditingController _stock;
  late final TextEditingController _low;
  late String _unit;

  bool get _isNew => widget.product == null;

  bool get _tracksStock => widget.product?.tracksStock ?? !isServiceUnit(_unit);

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.product?.name ?? '');
    _price = TextEditingController(
      text: widget.product == null ? '' : '${widget.product!.price}',
    );
    _cost = TextEditingController(
      text: widget.product?.costPrice == null ? '' : '${widget.product!.costPrice}',
    );
    _stock = TextEditingController(text: qtyText(widget.product?.stock ?? 0));
    _low = TextEditingController(text: qtyText(widget.product?.lowStockThreshold ?? 5));
    _unit = widget.product?.unit ?? 'pcs';
  }

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _cost.dispose();
    _stock.dispose();
    _low.dispose();
    super.dispose();
  }

  num? get _stockValue => roundQty(num.tryParse(_stock.text.trim()));

  /// The selling price: as typed, or with only the cost typed, the cost plus 25%.
  int? get _sellAt {
    final typed = int.tryParse(_price.text.trim());
    if (typed != null) return typed;
    final cost = int.tryParse(_cost.text.trim());
    return cost == null ? null : markedUp(cost);
  }

  String get _unitWord => _unit == 'pcs' ? tr('items') : tr(_unit);

  void _step(int by) {
    final next = (_stockValue ?? 0) + by;
    setState(() => _stock.text = qtyText(next < 0 ? 0 : next));
  }

  @override
  AppState get voiceApp => widget.appState;

  /// Ways to say each unit, in English and Nepali.
  static const _unitWords = <String, List<String>>{
    'pcs': ['pieces', 'piece', 'pcs', 'wata', 'gota', 'ota', 'than', 'वटा', 'गोटा', 'थान'],
    'dozen': ['dozen', 'darjan', 'दर्जन'],
    'packet': ['packet', 'packets', 'poka', 'pyaket', 'प्याकेट', 'पोका'],
    'kg': ['kg', 'kilo', 'kilos', 'kilogram', 'keji', 'केजी', 'किलो'],
    'g': ['gram', 'grams', 'ग्राम'],
    'l': ['litre', 'liter', 'litres', 'liters', 'litar', 'लिटर'],
    'ml': ['ml', 'millilitre', 'milliliter', 'मिलिलिटर'],
    'm': ['metre', 'meter', 'metres', 'mitar', 'मिटर'],
    'hour': ['hour', 'per hour', 'ghanta', 'घण्टा'],
    'job': ['job', 'per job', 'kaam', 'काम'],
    'session': ['session', 'per session', 'सेसन'],
  };

  String _rupees(String text) => tr('{rate} rupees', {'rate': text});

  /// The product's fields in order, as on screen, for filling by voice one at a time.
  List<VoiceField> _voiceFields() => [
        VoiceField(
          id: 'name',
          kind: FieldKind.text,
          label: tr('Product name'),
          question: tr('What is the product called?'),
          value: () => _name.text.trim(),
          apply: (a) {
            setState(() => _name.text = a.text!);
            return null;
          },
        ),
        if (_isNew)
          VoiceField(
            id: 'unit',
            kind: FieldKind.choice,
            label: tr('Counted in'),
            question: tr('How is it counted: pieces, kilos, litres, packets, or is it a service?'),
            choices: [
              for (final (value, words) in [...stockUnits, ...serviceUnits])
                VoiceChoice<Object?>(value, words, _unitWords[value] ?? const []),
            ],
            value: () => tr([...stockUnits, ...serviceUnits].firstWhere((u) => u.$1 == _unit).$2),
            apply: (a) {
              setState(() => _unit = a.choice! as String);
              return null;
            },
          ),
        VoiceField(
          id: 'price',
          kind: FieldKind.money,
          optional: true,
          label: tr('Selling price'),
          question: _unit == 'pcs'
              ? tr('What do you sell one for, in rupees? Or say skip to use the cost plus 25%.')
              : tr('What do you sell one {unit} for, in rupees? Or say skip to use the cost plus 25%.', {'unit': tr(_unit)}),
          value: () => _price.text.trim().isEmpty ? null : _rupees(_price.text.trim()),
          apply: (a) {
            final rupees = a.number!.round();
            if (rupees <= 0) return tr('Please say the amount in rupees, like 550.');
            setState(() => _price.text = '$rupees');
            return null;
          },
        ),
        VoiceField(
          id: 'cost',
          kind: FieldKind.money,
          optional: true,
          buying: true,
          label: tr('Cost price'),
          question: tr('What do you pay for one, in rupees?'),
          value: () => _cost.text.trim().isEmpty ? null : _rupees(_cost.text.trim()),
          apply: (a) {
            final rupees = a.number!.round();
            if (rupees <= 0) return tr('Please say the amount in rupees, like 550.');
            setState(() => _cost.text = '$rupees');
            return null;
          },
        ),
        if (_tracksStock) ...[
          VoiceField(
            id: 'stock',
            kind: FieldKind.quantity,
            label: tr('In stock'),
            question: tr('How many {unit} do you have in stock?', {'unit': _unitWord}),
            value: () => _stockValue == null ? null : '${qtyText(_stockValue!)} $_unitWord',
            apply: (a) {
              setState(() => _stock.text = qtyText(roundQty(a.number!)!));
              return null;
            },
          ),
          VoiceField(
            id: 'low',
            kind: FieldKind.quantity,
            label: tr('Low stock warning'),
            question: tr('Warn you when the stock is down to how many?'),
            value: () => _low.text.trim().isEmpty ? null : '${_low.text.trim()} $_unitWord',
            apply: (a) {
              setState(() => _low.text = qtyText(roundQty(a.number!)!));
              return null;
            },
          ),
        ],
      ];

  Future<bool> _saveByVoice() async {
    if (!_form.currentState!.validate()) return false;
    _save();
    return true;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final existing = widget.product;
    final price = _sellAt!;
    final cost = int.tryParse(_cost.text.trim());
    final stock = _tracksStock ? _stockValue! : 0;
    final low = _tracksStock ? roundQty(num.tryParse(_low.text.trim())) ?? 0 : 0;
    Navigator.of(context).pop(
      existing?.copyWith(
            name: _name.text.trim(),
            price: price,
            stock: stock,
            lowStockThreshold: low,
            costPrice: () => cost,
          ) ??
          Product(
            id: 'product-${DateTime.now().microsecondsSinceEpoch}',
            name: _name.text.trim(),
            price: price,
            costPrice: cost,
            stock: stock,
            lowStockThreshold: low,
            unit: _unit,
            tracksStock: _tracksStock,
            visual: ProductVisual.values[DateTime.now().second % 4],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final stock = _stockValue;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Form(
        key: _form,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      _isNew
                          ? tr('Add a product')
                          : tr('Update {name}', {'name': widget.product!.name}),
                      style: TextStyle(fontSize: 22, color: p.text),
                    ),
                  ),
                ),
                BizIconButton(
                  icon: BizIcons.close,
                  label: tr('Close'),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            VoiceFillPanel(session: voice, app: widget.appState),
            if (canSpeak) ...[
              const SizedBox(height: 16),
              VoiceFillButton(
                running: voiceRunning,
                onStart: () => fillByVoice(_ProductVoice(this)),
                onStop: stopVoice,
              ),
            ],
            const SizedBox(height: 16),
            TextFormField(
              controller: _name,
              decoration: InputDecoration(labelText: tr('Product name')),
              textCapitalization: TextCapitalization.sentences,
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? tr('Enter a name.') : null,
            ),
            const SizedBox(height: 12),
            if (_isNew) ...[
              DropdownButtonFormField<String>(
                initialValue: _unit,
                isExpanded: true,
                decoration: InputDecoration(labelText: tr('Counted in')),
                items: [
                  for (final (value, words) in [...stockUnits, ...serviceUnits])
                    DropdownMenuItem(value: value, child: Text(tr(words))),
                ],
                onChanged: (value) => setState(() => _unit = value ?? 'pcs'),
              ),
              const SizedBox(height: 12),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _price,
                    decoration: InputDecoration(
                      labelText: _unit == 'pcs' ? tr('Selling price each') : tr('Selling price per {unit}', {'unit': tr(_unit)}),
                      prefixText: 'रु ',
                      // Left empty with a cost: the cost plus 25%, shown as it will be.
                      hintText: _price.text.trim().isEmpty && _sellAt != null ? '$_sellAt' : null,
                      helperText: _price.text.trim().isEmpty && _sellAt != null
                          ? tr('Cost + 25%')
                          : tr('Or leave empty: cost + 25%'),
                      helperMaxLines: 2,
                    ),
                    keyboardType: TextInputType.number,
                    inputFormatters: [const LatinDigits(), FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => setState(() {}),
                    validator: (v) => (_sellAt ?? 0) <= 0
                        ? (int.tryParse(_cost.text.trim()) == null && (v ?? '').trim().isEmpty
                            ? tr('Enter a selling price, or a cost price.')
                            : tr('Enter a price above zero.'))
                        : null,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextFormField(
                    controller: _cost,
                    decoration: InputDecoration(
                      labelText: tr('Cost price'),
                      helperText: tr('Optional · what you pay'),
                      prefixText: 'रु ',
                    ),
                    keyboardType: TextInputType.number,
                    inputFormatters: [const LatinDigits(), FilteringTextInputFormatter.digitsOnly],
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            Builder(
              builder: (context) {
                final price = _sellAt;
                final cost = int.tryParse(_cost.text.trim());
                if (price == null || cost == null) return const SizedBox.shrink();
                final margin = price - cost;
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      margin >= 0
                          ? '${tr('Profit {amount}', {'amount': Fmt.rs(margin)})} ${_unit == 'pcs' ? tr('on each') : tr('per {unit}', {'unit': tr(_unit)})}${price > 0 ? ' (${L.digits('${(margin * 100 / price).round()}')}%)' : ''}'
                          : tr('You lose {amount} {per} at this price', {'amount': Fmt.rs(-margin), 'per': _unit == 'pcs' ? tr('on each') : tr('per {unit}', {'unit': tr(_unit)})}),
                      style: TextStyle(
                        color: margin >= 0 ? p.success : p.error,
                        fontWeight: BizType.semibold,
                      ),
                    ),
                  ),
                );
              },
            ),
            if (_tracksStock) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: BizIconButton(
                      icon: BizIcons.minus,
                      label: tr('One less in stock'),
                      onPressed: (stock ?? 0) > 0 ? () => _step(-1) : null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextFormField(
                      controller: _stock,
                      decoration: InputDecoration(
                        labelText: tr('In stock ({_unitWord})', {'_unitWord': _unitWord}),
                        helperText: _isNew
                            ? null
                            : tr('Was {stock}. Type the new count.', {'stock': widget.product!.stockLabel}),
                      ),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [const LatinDigits(), 
                        FilteringTextInputFormatter.allow(
                          RegExp(r'^\d*\.?\d{0,3}'),
                        ),
                      ],
                      onChanged: (_) => setState(() {}),
                      validator: (v) => num.tryParse((v ?? '').trim()) == null
                          ? tr('Enter a number, such as 12 or 2.5.')
                          : null,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: BizIconButton(
                      icon: BizIcons.plus,
                      label: tr('One more in stock'),
                      onPressed: () => _step(1),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  tr('In stock: {qty} {unit}', {'qty': stock == null ? '–' : L.digits(qtyText(stock)), 'unit': _unitWord}),
                  style: TextStyle(
                    color: p.teal,
                    fontWeight: BizType.bold,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _low,
                decoration: InputDecoration(
                  labelText: tr('Warn me when stock is at or below ({_unitWord})', {'_unitWord': _unitWord}),
                ),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [const LatinDigits(), FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,3}'))],
              ),
            ],
            const SizedBox(height: 20),
            BizButton(
              label: tr('Save product'),
              icon: BizIcons.check,
              expand: true,
              onPressed: _save,
            ),
          ],
        ),
      ),
    );
  }
}

/// The product sheet as a voice form: asked one field at a time ([WaterfallVoice]).
class _ProductVoice extends VoiceForm {
  _ProductVoice(this.sheet);
  final _ProductSheetState sheet;

  @override
  List<VoiceField> fields() => sheet._voiceFields();

  @override
  Future<bool> save() => sheet._saveByVoice();
}
