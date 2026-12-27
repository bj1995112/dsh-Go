// 设置 › 能力 › 图像与视频 (docs/design/media-generation.md §5.8): the curated
// page over the media plugin's settings (ui/settings/media/), found under the
// namespace whose schema carries the catalogue (the host may rename the
// instance), else the plugin's own name. The schema form is not drawn here
// any more: services, keys, defaults and the cost guard are curated rows.
// Without the plugin on this host: 「在此主机上安装」, which installs the
// official market's media plugin (docs/design/plugin-seams.md).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/engine_settings_state.dart';
import '../../state/connection_state.dart';
import '../../state/media_generation.dart';
import '../../state/hosts_state.dart';
import '../../runtime/runtime_state.dart';
import '../../share_code/guest_fs.dart';
import '../../state/android_features.dart';
import '../../state/plugins/local_plugin_archive.dart';
import '../../state/plugins_state.dart';
import '../common/app_sheet.dart';
import '../common/empty_view.dart';
import '../plugins/plugin_actions.dart' show installMarketEntry, runPluginInstall;
import '../plugins/plugin_detail_sheet.dart' show showMarketPluginSheet;
import '../plugins/plugin_widgets.dart' show PluginInstallProgress;
import '../plugins/plugins_screen.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import 'media/media_settings_home.dart';

class MediaSettingsPage extends ConsumerWidget {
  const MediaSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final namespaces = ref.watch(engineSettingsProvider.select((s) => s.value?.namespaces));
    final ns =
        (namespaces == null ? null : mediaNamespacesOf(namespaces).firstOrNull) ??
        mediaSettingsNamespaces.where((n) => namespaces?.containsKey(n) ?? false).firstOrNull;
    final plugin = ref.watch(mediaPluginProvider);
    if (ns != null) return MediaSettingsHomePage(ns: ns);
    // Still reading what the host has: the scaffold's own loading state.
    if (namespaces == null && plugin == MediaPluginState.ready) {
      return MediaSettingsHomePage(ns: mediaSettingsNamespaces.first);
    }
    return AppPage.list(title: l10n.mediaSettingsTitle, children: const [SizedBox(height: 48), MediaInstallPrompt()]);
  }
}

/// 「图像与视频」 · 「这台主机还没有图像与视频插件」 · 「在此主机上安装」, which
/// installs the official market's media plugin on this host, its progress in
/// place. Where that can't happen from here (a relay host, safe mode, an app
/// too old for it) the plugin's market page says why; without a market entry,
/// or with the plugin installed but off, the plugin pages take over.
class MediaInstallPrompt extends ConsumerWidget {
  const MediaInstallPrompt({super.key, this.compact = false, this.onInstalled});

  final bool compact;

  /// The plugin is on this host now (the sheet closes).
  final VoidCallback? onInstalled;

  /// The bundled plugin archive (tooling/pack-dsh-media.py). The npm release
  /// caps its DSH ranges below 0.4 and this fork cannot publish a widened
  /// one, so on the local host the app installs its own copy; remote hosts
  /// (and any bundled-install failure) fall back to the market entry.
  static const _bundledAsset = 'assets/media/dsh-media.tgz';
  static const _bundledName = '@ccch1mneyyy/dsh-media';

  Future<PluginInstallJob?> _installBundled(BuildContext context, WidgetRef ref, {required bool replace}) async {
    final guest = await GuestFs.local();
    if (guest == null) return null;
    final data = await rootBundle.load(_bundledAsset);
    final tmp = await Directory.systemTemp.createTemp('dsh-media-');
    LocalPluginArchive? archive;
    var keep = false;
    try {
      final file = File('${tmp.path}/dsh-media.tgz');
      await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      final staged = await LocalPluginArchive.stage(file, guest);
      archive = staged;
      if (!context.mounted) return null;
      final direct = ref.read(localRuntimeProvider).status.directEngineActive;
      final spec = staged.specFor(direct: direct);
      // replaceInstalled removes the old (incompatible) copy first; DSH has
      // no in-place upgrade. The queue then requires an engine restart.
      final job = await runPluginInstall(
        context,
        PluginInstallRequest(
          name: staged.name,
          spec: spec,
          title: context.l10n.mediaInstallTitle,
          localArchive: true,
          replaceInstalled: replace,
        ),
      );
      keep =
          job.request.spec == spec &&
          (job.result?.succeeded == true ||
              job.result?.bundle != null ||
              job.failure?.canApproveBuilds == true ||
              job.failure?.kind == PluginFailureKind.resultUnknown);
      return job;
    } finally {
      if (!keep) await archive?.discard();
      try {
        await tmp.delete(recursive: true);
      } on FileSystemException {
        // The staged copy in the guest imports dir is what the engine reads.
      }
    }
  }

  Future<void> _install(BuildContext context, WidgetRef ref, MarketEntry? entry) async {
    final listed =
        ref
            .read(installedPluginsProvider)
            .value
            ?.any((b) => isMediaPluginName(b.name) && (b.installed || b.availability == 'profile')) ??
        false;
    final host = ref.read(pluginHostProvider);
    // Local host: bundled archive first, including replacing an installed
    // copy the engine skipped as incompatible (the missing namespace is why
    // this prompt is showing at all).
    if (host != null && host.isLocal && host.canInstall) {
      final container = ProviderScope.containerOf(context, listen: false);
      final originHost = container.read(activeHostProvider);
      try {
        final job = await _installBundled(context, ref, replace: listed);
        if (job?.phase == PluginInstallPhase.succeeded &&
            context.mounted &&
            container.read(activeHostProvider) == originHost) {
          onInstalled?.call();
          return;
        }
        if (job != null) return; // The queue already reported the outcome.
      } on Object {
        // Bundled copy unreadable: fall through to the market below.
      }
      if (!context.mounted) return;
    }
    if (entry == null || listed) {
      await openMediaPluginMarket(context, tab: listed ? PluginsTab.installed : PluginsTab.market);
      return;
    }
    if (host == null || !host.canInstall || marketNeedsApp(entry, ref.read(appVersionProvider)) != null) {
      await showMarketPluginSheet(context, entry);
      return;
    }
    // This consumer closes its sheet; the shared install result may still be
    // returned after its Host or route has lost ownership.
    final container = ProviderScope.containerOf(context, listen: false);
    final originHost = container.read(activeHostProvider);
    final route = ModalRoute.of(context);
    var retired = false;
    final hostChanges = container.listen(activeHostProvider, (_, next) {
      if (next != originHost) retired = true;
    });
    // A display PluginHost can disappear/rebuild while this same client
    // recovers a lost install response. Only a replacement client retires it.
    final connectionChanges = container.listen(activeConnectionProvider, (_, next) {
      final client = next.value?.client;
      if (client != null && !identical(client, host.client)) retired = true;
    });
    try {
      final job = await installMarketEntry(context, entry);
      if (job?.phase == PluginInstallPhase.succeeded &&
          context.mounted &&
          !retired &&
          container.read(activeHostProvider) == originHost &&
          identical(container.read(activeConnectionProvider).value?.client, host.client) &&
          route?.isCurrent == true) {
        onInstalled?.call();
      }
    } finally {
      hostChanges.close();
      connectionChanges.close();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final namespaces = ref.watch(engineSettingsProvider.select((s) => s.value?.namespaces));
    final ns =
        (namespaces == null ? null : mediaNamespacesOf(namespaces).firstOrNull) ??
        mediaSettingsNamespaces.where((n) => namespaces?.containsKey(n) ?? false).firstOrNull;
    final plugin = ref.watch(mediaPluginProvider);
    if (ns != null) return MediaSettingsHomePage(ns: ns);
    // Still reading what the host has: the scaffold's own loading state.
    if (namespaces == null && plugin == MediaPluginState.ready) {
      return MediaSettingsHomePage(ns: mediaSettingsNamespaces.first);
    }
    return AppPage.list(title: l10n.mediaSettingsTitle, children: const [SizedBox(height: 48), MediaInstallPrompt()]);
  }
}

/// 「图像与视频」 · 「这台主机还没有图像与视频插件」 · 「在此主机上安装」, which
/// installs the official market's media plugin on this host, its progress in
/// place. Where that can't happen from here (a relay host, safe mode, an app
/// too old for it) the plugin's market page says why; without a market entry,
/// or with the plugin installed but off, the plugin pages take over.
class MediaInstallPrompt extends ConsumerWidget {
  const MediaInstallPrompt({super.key, this.compact = false, this.onInstalled});

  final bool compact;

  /// The plugin is on this host now (the sheet closes).
  final VoidCallback? onInstalled;

  Future<void> _install(BuildContext context, WidgetRef ref, MarketEntry? entry) async {
    final listed =
        ref
            .read(installedPluginsProvider)
            .value
            ?.any((b) => isMediaPluginName(b.name) && (b.installed || b.availability == 'profile')) ??
        false;
    if (entry == null || listed) {
      await openMediaPluginMarket(context, tab: listed ? PluginsTab.installed : PluginsTab.market);
      return;
    }
    final host = ref.read(pluginHostProvider);
    if (host == null || !host.canInstall || marketNeedsApp(entry, ref.read(appVersionProvider)) != null) {
      await showMarketPluginSheet(context, entry);
      return;
    }
    // This consumer closes its sheet; the shared install result may still be
    // returned after its Host or route has lost ownership.
    final container = ProviderScope.containerOf(context, listen: false);
    final originHost = container.read(activeHostProvider);
    final route = ModalRoute.of(context);
    var retired = false;
    final hostChanges = container.listen(activeHostProvider, (_, next) {
      if (next != originHost) retired = true;
    });
    // A display PluginHost can disappear/rebuild while this same client
    // recovers a lost install response. Only a replacement client retires it.
    final connectionChanges = container.listen(activeConnectionProvider, (_, next) {
      final client = next.value?.client;
      if (client != null && !identical(client, host.client)) retired = true;
    });
    try {
      final job = await installMarketEntry(context, entry);
      if (job?.phase == PluginInstallPhase.succeeded &&
          context.mounted &&
          !retired &&
          container.read(activeHostProvider) == originHost &&
          identical(container.read(activeConnectionProvider).value?.client, host.client) &&
          route?.isCurrent == true) {
        onInstalled?.call();
      }
    } finally {
      hostChanges.close();
      connectionChanges.close();
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final entry = ref.watch(mediaMarketEntryProvider);
    final job = ref.watch(
      pluginInstallsProvider.select((jobs) => jobs[MediaInstallPrompt._bundledName] ?? jobs[entry?.name]),
    );
    final heal = ref.watch(mediaHealStateProvider).value;
    // Installed and off still has the plugin pages to go to; otherwise this engine has no way to get it.
    final refused =
        (ref.watch(pluginHostProvider)?.installRefused ?? false) &&
        !(ref
                .watch(installedPluginsProvider)
                .value
                ?.any((b) => isMediaPluginName(b.name) && (b.installed || b.availability == 'profile')) ??
            false);
    return EmptyView(
      icon: AppIcons.generateMedia,
      compact: compact,
      title: l10n.mediaInstallTitle,
      message: refused
          ? l10n.marketInstallRefused
          : switch (heal) {
              'healed' || 'already-ok' => l10n.mediaHealRestartBody,
              'failed' => l10n.mediaHealFailedBody,
              _ => l10n.mediaInstallBody,
            },
      action: refused
          ? null
          : job != null && job.isActive
          ? ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: PluginInstallProgress(
                job: job,
                onCancel: () => unawaited(ref.read(pluginInstallsProvider.notifier).cancel(job.request.name)),
              ),
            )
          : OutlinedButton(
              onPressed: () => unawaited(_install(context, ref, entry)),
              style: OutlinedButton.styleFrom(
                minimumSize: Size(0, compact ? 38 : 44),
                padding: const EdgeInsets.symmetric(horizontal: 20),
              ),
              child: Text(l10n.mediaInstallAction),
            ),
    );
  }
}

/// The plugin market, where the media plugin is installed on this host (or
/// [tab]: the installed list, where it is updated).
Future<void> openMediaPluginMarket(BuildContext context, {PluginsTab tab = PluginsTab.market}) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PluginsScreen(initialTab: tab)));

/// 生成 where the plugin runs but its catalogue is missing, damaged or of a
/// version this app doesn't know (§4.3): no generation mode, and a word that
/// chat works as usual. The installed plugins (to update it) are one tap away.
Future<void> showMediaUnavailableSheet(BuildContext context) => showAppSheet<void>(
  context,
  builder: (sheet) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: EmptyView(
        icon: AppIcons.generateMedia,
        compact: true,
        title: context.l10n.mediaUnavailableTitle,
        message: context.l10n.mediaUnavailableBody,
        actionLabel: context.l10n.mediaUnavailableAction,
        onAction: () {
          Navigator.of(sheet).pop();
          openMediaPluginMarket(context, tab: PluginsTab.installed);
        },
      ),
    ),
  ),
);

/// 生成 on a host without the plugin (§2.2, M7): the same prompt as a sheet,
/// closed once the plugin is installed.
Future<void> showMediaInstallSheet(BuildContext context) => showAppSheet<void>(
  context,
  builder: (sheet) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: MediaInstallPrompt(compact: true, onInstalled: () => Navigator.of(sheet).pop()),
    ),
  ),
);

/// Last dsh-media heal outcome the Android launcher wrote before starting
/// the engine (`root/.dsh/dsh-media-heal.json`): not-installed / healed /
/// already-ok / failed. Null off Android or before the first heal run.
final mediaHealStateProvider = FutureProvider.autoDispose<String?>((ref) async {
  if (ref.watch(operatingSystemProvider) != 'android') return null;
  final guest = await GuestFs.local();
  if (guest == null) return null;
  try {
    final file = guest.file('${GuestFs.dshHome}/dsh-media-heal.json');
    if (!file.existsSync()) return null;
    final value = jsonDecode(file.readAsStringSync());
    return value is Map ? value['state'] as String? : null;
  } on Object {
    return null;
  }
});
