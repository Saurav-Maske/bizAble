import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../app/biz_able_theme.dart';
import '../../app/biz_scaffold.dart';
import '../../app/phone_settings.dart';
import '../../ui/nepali_voice_note.dart';
import '../../ui/online_voice_switch.dart';
import '../../ui/biz_icon.dart';
import '../../ui/feedback.dart';
import '../../ui/widgets.dart';
import '../customers/credit_screen.dart';
import '../data/data_screen.dart';
import '../bills/bills_screen.dart';
import '../invoices/invoices_screen.dart';
import '../voice/voice_fill_ui.dart';
import '../../l10n/l10n.dart';

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, required this.appState, this.onBack});

  final AppState appState;

  /// Simplified opens this page from a box on its home: a way back to it.
  final VoidCallback? onBack;

  Future<void> _chooseLanguage(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Align(alignment: Alignment.centerLeft, child: Eyebrow(tr('App language'))),
            ),
            RadioGroup<AppLanguage>(
              groupValue: appState.language,
              onChanged: (value) async {
                if (value != null) appState.setLanguage(value);
                // If the phone can't say Nepali yet, keep the sheet open to show how to fix it.
                if (value == AppLanguage.nepali && (await NepaliVoice.check()).needsAction) return;
                if (sheet.mounted) Navigator.of(sheet).pop();
              },
              child: Column(
                children: [
                  for (final language in AppLanguage.values)
                    RadioListTile<AppLanguage>(
                      value: language,
                      title: Text(language.label),
                      subtitle: Text(language.hint),
                    ),
                ],
              ),
            ),
            ListenableBuilder(
              listenable: appState,
              builder: (context, _) => appState.language == AppLanguage.nepali
                  ? const NepaliVoiceNote(padding: EdgeInsets.fromLTRB(20, 4, 20, 4))
                  : const SizedBox.shrink(),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Align(alignment: Alignment.centerLeft, child: Eyebrow(tr('Dates'))),
            ),
            RadioGroup<bool>(
              groupValue: appState.bikramSambat,
              onChanged: (value) {
                if (value != null) appState.setBikramSambat(value);
                Navigator.of(sheet).pop();
              },
              child: Column(
                children: [
                  RadioListTile<bool>(
                    value: true,
                    title: Text(tr('Bikram Sambat (BS)')),
                    subtitle: Text(tr('Months like Poush and Magh')),
                  ),
                  RadioListTile<bool>(
                    value: false,
                    title: Text(tr('English calendar (AD)')),
                    subtitle: Text(tr('Months like December and January')),
                  ),
                ],
              ),
            ),
            if (appState.onlineVoiceOffered) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Align(alignment: Alignment.centerLeft, child: Eyebrow(tr('Voice'))),
              ),
              OnlineVoiceSwitch(appState: appState, padding: const EdgeInsets.symmetric(horizontal: 20)),
            ],
            const SizedBox(height: 12),
          ],
          ),
        ),
      ),
    );
  }

  Future<void> _editBusiness(BuildContext context) async {
    final values = await showModalBottomSheet<(String, String, String)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (_) => _BusinessSheet(appState: appState),
    );
    if (values == null || !context.mounted) return;
    if (values.$1.isEmpty) return;
    await attempt(
      context,
      () => appState.updateBusiness(name: values.$1, ownerName: values.$2, location: values.$3),
      done: tr('Business details saved.'),
    );
  }

  Future<void> _signOut(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('Sign out?')),
        content: Text(
          appState.isGuest
              ? tr('Your guest business stays on the server. Continue as guest on this phone to get it back.')
              : tr('Your records stay safe. Sign in with Google to see them again.'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialog).pop(false), child: Text(tr('Not now'))),
          TextButton(onPressed: () => Navigator.of(dialog).pop(true), child: Text(tr('Sign out'))),
        ],
      ),
    );
    if (ok == true && context.mounted) await attempt(context, appState.signOut);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = appState.business;
    // A flat row: a small teal icon, the title, a short value, an arrow. The description is
    // not shown, to keep the page calm, but screen readers still hear it.
    Widget item(
      BizIcons icon,
      String title,
      String description,
      VoidCallback onTap, {
      String? value,
      bool danger = false,
    }) {
      final color = danger ? p.error : p.text;
      // Simplified shows the row's name only; the value is still read out.
      final shown = p.simple ? null : value;
      // With large text the value goes under the title, so the title is never broken mid-word.
      final stacked = MediaQuery.textScalerOf(context).scale(16) > 16 * 1.2;
      final titleText = Text(
        title,
        style: TextStyle(fontWeight: BizType.semibold, fontSize: BizType.body, color: color),
      );
      final valueStyle = TextStyle(color: p.muted, fontSize: BizType.readable);
      return Semantics(
        button: true,
        label: tr('{title}. {subtitle}', {'title': title, 'subtitle': value ?? description}),
        hint: value == null ? null : description,
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
              child: Row(
                children: [
                  BizIcon(icon, size: 21, color: danger ? p.error : p.teal),
                  const SizedBox(width: 14),
                  Expanded(
                    flex: 3,
                    child: stacked && shown != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              titleText,
                              Text(shown, style: valueStyle),
                            ],
                          )
                        : titleText,
                  ),
                  if (shown != null && !stacked) ...[
                    const SizedBox(width: 10),
                    // Fills its share of the row, so the value and the arrow line up at the right.
                    Expanded(
                      flex: 2,
                      child: Text(shown, textAlign: TextAlign.right, style: valueStyle),
                    ),
                  ],
                  if (!danger) ...[
                    const SizedBox(width: 6),
                    BizIcon(BizIcons.arrow, size: 18, color: p.muted),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    // A labelled group of rows with hairlines between them, on the page itself.
    Widget section(String label, List<Widget> rows) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupLabel(label),
        for (final (i, row) in rows.indexed) ...[
          if (i > 0) Divider(height: 1, thickness: 1, color: p.border),
          row,
        ],
      ],
    );

    return Column(
      children: [
        PageHeader(title: tr('Profile'), onBack: onBack),
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              BizSpacing.page,
              BizSpacing.page,
              BizSpacing.page,
              scrollBottomPadding(context),
            ),
            children: [
              // Name, shop and Edit are read one by one, not run together.
              Semantics(
                container: true,
                explicitChildNodes: true,
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: Container(
                        width: 60,
                        height: 60,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: p.yellow, shape: BoxShape.circle),
                        child: Text(
                          b.initials,
                          style: const TextStyle(
                            color: Color(0xFF172B3A),
                            fontWeight: BizType.heavy,
                            fontSize: 18,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            container: true,
                            child: Text(
                              b.ownerName,
                              style: TextStyle(fontSize: 18, fontWeight: BizType.bold, color: p.text),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [b.name, if (b.location.trim().isNotEmpty) b.location].join(' · '),
                            style: TextStyle(color: p.muted, fontSize: BizType.readable),
                          ),
                        ],
                      ),
                    ),
                    BizTextButton(
                      label: tr('Edit'),
                      semanticLabel: tr('Edit profile'),
                      onPressed: () => appState.connected
                          ? _editBusiness(context)
                          : ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  tr(
                                    'Profile editing arrives with sign-in. You are using a sample business.',
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              if (appState.connected)
                section(tr('Money'), [
                  if (appState.canInvoice) ...[
                    item(
                      BizIcons.send,
                      tr('Invoices'),
                      tr('Bill customers and share an eSewa pay link'),
                      () => openInvoices(context, appState),
                    ),
                    item(
                      BizIcons.profile,
                      tr('Who owes you'),
                      tr('Customer credit: payments and reminders'),
                      () => openCredit(context, appState),
                    ),
                    item(
                      BizIcons.box,
                      tr('Bills from dealers'),
                      tr('Accept, reject and pay with eSewa'),
                      () => openBills(context, appState),
                    ),
                  ] else if (appState.backend!.auth.googleAvailable)
                    item(
                      BizIcons.profile,
                      tr('Keep this business with Google'),
                      tr('Sign in to save it and use invoices and bills'),
                      () => attempt(context, appState.upgradeGuest, done: tr('Signed in with Google.')),
                    )
                  else
                    item(
                      BizIcons.profile,
                      tr('Invoices and bills'),
                      tr('Sign in with Google on the phone app to use them'),
                      () {},
                    ),
                ]),
              section(tr('Your experience'), [
                item(
                  BizIcons.accessibility,
                  tr('Accessibility & display'),
                  tr('Text size, contrast and simpler screens'),
                  () => openAccessibility(context, appState),
                  value: appState.presetSummary,
                ),
                item(
                  BizIcons.language,
                  tr('Language and dates'),
                  appState.onlineVoiceOffered ? tr('App language, calendar and online voice') : tr('App language and calendar'),
                  () => _chooseLanguage(context),
                  value: '${appState.language.label} · ${appState.bikramSambat ? tr('BS') : tr('AD')}',
                ),
                item(
                  BizIcons.volume,
                  tr('Voice & speech'),
                  tr('Read-aloud settings'),
                  () => openAccessibility(context, appState),
                ),
              ]),
              section(tr('Tools & support'), [
                item(
                  BizIcons.insights,
                  tr('Business insights'),
                  tr('Trends, best sellers and profit'),
                  () => openInsights(context, appState),
                ),
                if (appState.connected)
                  item(
                    BizIcons.box,
                    tr('Import and export'),
                    tr('Inventory and records as CSV files'),
                    () => openData(context, appState),
                  ),
              ]),
              if (appState.connected) ...[
                const SizedBox(height: 18),
                Divider(height: 1, thickness: 1, color: p.border),
                item(
                  BizIcons.close,
                  tr('Sign out'),
                  appState.user?.email ??
                      (appState.isGuest ? tr('Guest on this phone') : appState.user?.name ?? ''),
                  () => _signOut(context),
                  danger: true,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// The business's details, typed or said one at a time.
class _BusinessSheet extends StatefulWidget {
  const _BusinessSheet({required this.appState});
  final AppState appState;

  @override
  State<_BusinessSheet> createState() => _BusinessSheetState();
}

class _BusinessSheetState extends State<_BusinessSheet> with VoiceFill<_BusinessSheet> {
  late final _name = TextEditingController(text: widget.appState.business.name);
  late final _owner = TextEditingController(text: widget.appState.business.ownerName);
  late final _location = TextEditingController(text: widget.appState.business.location);

  @override
  AppState get voiceApp => widget.appState;

  @override
  void dispose() {
    _name.dispose();
    _owner.dispose();
    _location.dispose();
    super.dispose();
  }

  Future<bool> _save() async {
    if (_name.text.trim().isEmpty) return false;
    Navigator.of(context).pop((_name.text.trim(), _owner.text.trim(), _location.text.trim()));
    return true;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Eyebrow(tr('Your business')),
              VoiceFillPanel(session: voice, app: widget.appState),
              if (canSpeak) ...[
                const SizedBox(height: 12),
                VoiceFillButton(
                  running: voiceRunning,
                  onStart: () => fillByVoice(SimpleVoiceForm(
                    () => businessVoiceFields(business: _name, owner: _owner, location: _location, update: setState),
                    _save,
                  )),
                  onStop: stopVoice,
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(labelText: tr('Business name')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _owner,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(labelText: tr('Your name')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _location,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(labelText: tr('Location')),
              ),
              const SizedBox(height: 16),
              BizButton(label: tr('Save'), expand: true, onPressed: _save),
            ],
          ),
        ),
      );
}
