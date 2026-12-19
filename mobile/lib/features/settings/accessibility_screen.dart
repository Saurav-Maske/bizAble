import 'package:material_ui/material_ui.dart';

import '../../app/app_state.dart';
import '../../app/biz_able_theme.dart';
import '../../app/biz_scaffold.dart';
import '../../ui/widgets.dart';
import '../../l10n/l10n.dart';

class AccessibilityScreen extends StatelessWidget {
  const AccessibilityScreen({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appState,
      builder: (context, _) {
        final p = context.palette;
        return BizScaffold(
          appState: appState,
          summary:
              tr('Accessibility settings. Current setup: {presetSummary}. Text size {textSize} percent.', {'presetSummary': appState.presetSummary, 'textSize': appState.textSize}),
          body: Column(
            children: [
              PageHeader(
                title: tr('Accessibility'),
                subtitle: tr('Changes apply straight away'),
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
                    GroupLabel(tr('Display & reading')),
                    GroupedList(
                      children: [
                        TextSizeRow(appState: appState),
                        ...settingToggles(appState),
                      ],
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: BizTextButton(
                        label: tr('Back to standard'),
                        semanticLabel: tr('Back to standard: turn these off and reset text size'),
                        onPressed: appState.isPresetSelected(Preset.standard)
                            ? null
                            : () => appState.selectPreset(Preset.standard),
                      ),
                    ),
                    const SizedBox(height: 6),
                    BizCard(
                      padding: const EdgeInsets.all(15),
                      child: Semantics(
                        container: true,
                        label: tr('Text size preview'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Eyebrow(tr('Text size preview')),
                            const SizedBox(height: 10),
                            Text(
                              tr('The quick brown fox'),
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: BizType.bold,
                                color: p.text,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              tr('Clear text helps everyone run their business with confidence.'),
                              style: TextStyle(
                                color: p.muted,
                                fontSize: BizType.readable,
                              ),
                            ),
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
      },
    );
  }
}
