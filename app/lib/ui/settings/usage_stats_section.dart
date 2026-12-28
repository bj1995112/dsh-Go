// 设置 › 隐私与分享 › 改进 DSH Go: the switch for anonymous usage statistics
// (lib/usage/usage_stats.dart) and, under it, what goes out and to whom. A
// build with no endpoint (this fork's default) sends nothing: the footer
// says so and the switch is off and locked, as on HarmonyOS.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/android_features.dart';
import '../../usage/usage_stats.dart';
import 'settings_widgets.dart';

class UsageStatsSection extends ConsumerStatefulWidget {
  const UsageStatsSection({super.key});

  @override
  ConsumerState<UsageStatsSection> createState() => _UsageStatsSectionState();
}

class _UsageStatsSectionState extends ConsumerState<UsageStatsSection> {
  @override
  void initState() {
    super.initState();
    // The switch and its sentence on screen count as being told.
    unawaited(ref.read(usageStatsProvider.notifier).markNoticed());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final enabled = ref.watch(usageStatsProvider.select((s) => s.enabled));
    final endpoint = ref.watch(usageEndpointProvider);
    // Its report isn't in a shape the server takes yet: every day would be dropped.
    final os = ref.watch(operatingSystemProvider);
    final ohos = os == 'ohos';
    final locked = ohos || endpoint == null;
    return SettingsSection(
      title: l10n.usageStatsSection,
      footer: Text(switch ((endpoint, os)) {
        (null, _) => l10n.usageStatsForkNotSent,
        (_, 'ohos') => l10n.harmonyUsageNotSent,
        (final endpoint?, 'android') =>
          '${l10n.usageStatsAndroidFooter}\n${l10n.usageStatsRecipient(endpoint.host)}',
        (final endpoint?, _) => '${l10n.usageStatsFooter}\n${l10n.usageStatsRecipient(endpoint.host)}',
      }),
      children: [
        SettingsSwitchTile(
          spot: Spots.usageStats,
          value: enabled && !locked,
          onChanged: locked ? null : (on) => unawaited(ref.read(usageStatsProvider.notifier).setEnabled(on)),
        ),
      ],
    );
  }
}
