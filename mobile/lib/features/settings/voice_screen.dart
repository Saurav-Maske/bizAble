import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../app/biz_able_theme.dart';
import '../../app/biz_scaffold.dart';
import '../../l10n/l10n.dart';
import '../../ui/biz_icon.dart';
import '../../ui/nepali_voice_note.dart';
import '../../ui/online_voice_switch.dart';
import '../../ui/speech_setup_note.dart';
import '../../ui/widgets.dart';

/// How BizAble speaks and listens: the speaking speed, online voice, voice input on this
/// phone and the Nepali voice. (Voice Assisted, which reads screens aloud, is one of the
/// accessibility presets and stays with them.)
class VoiceScreen extends StatelessWidget {
  const VoiceScreen({super.key, required this.appState});

  final AppState appState;

  static const rates = [(0.75, 'Slow'), (1.0, 'Normal'), (1.25, 'Fast')]; // shown through tr()

  /// "Normal": the speed now, for the Profile row.
  static String rateLabel(double rate) =>
      tr(rates.firstWhere((r) => r.$1 == rate, orElse: () => rates[1]).$2);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final p = context.palette;
        final input = appState.speechInput;
        return BizScaffold(
          appState: appState,
          summary: tr('Voice and speech settings. Speaking speed {rate}.', {'rate': rateLabel(appState.speechRate)}),
          body: Column(
            children: [
              PageHeader(
                title: tr('Voice & speech'),
                subtitle: tr('How BizAble speaks and listens'),
                onBack: () => Navigator.of(context).pop(),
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
                    GroupLabel(tr('Speaking')),
                    BizCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  tr('Speech rate'),
                                  style: TextStyle(fontWeight: BizType.semibold, fontSize: BizType.body, color: p.text),
                                ),
                              ),
                              DropdownButtonHideUnderline(
                                child: Container(
                                  constraints: const BoxConstraints(minHeight: 44),
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  decoration: BoxDecoration(
                                    border: Border.all(color: p.border),
                                    borderRadius: BorderRadius.circular(BizRadius.sm),
                                  ),
                                  child: DropdownButton<double>(
                                    value: appState.speechRate,
                                    items: [
                                      for (final (rate, label) in rates)
                                        DropdownMenuItem(value: rate, child: Text(tr(label))),
                                    ],
                                    onChanged: (rate) {
                                      if (rate != null) appState.setSpeechRate(rate);
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          BizButton(
                            label: tr('Preview voice'),
                            icon: BizIcons.speaker,
                            style: BizButtonStyle.secondary,
                            expand: true,
                            onPressed: () => appState.speak(
                              tr('This is the BizAble voice preview. You can change the speaking speed anytime.'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (appState.onlineVoiceOffered) ...[
                      GroupLabel(tr('Online voice')),
                      BizCard(child: OnlineVoiceSwitch(appState: appState)),
                    ],
                    GroupLabel(tr('Voice input')),
                    if (input.available)
                      SpeechSetupNote(input: input)
                    else
                      Text(
                        tr('Speaking to BizAble works in the phone app. Here you can type instead.'),
                        style: TextStyle(color: p.muted, fontSize: BizType.readable),
                      ),
                    if (appState.language == AppLanguage.nepali) ...[
                      GroupLabel(tr('Nepali voice')),
                      const NepaliVoiceNote(),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

Future<void> openVoiceSettings(BuildContext context, AppState appState) {
  appState.speech.stop();
  return Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => VoiceScreen(appState: appState)));
}
