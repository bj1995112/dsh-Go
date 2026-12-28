import '../l10n/l10n.dart';
import '../plugins/seams/slot_catalog.dart' show slotCatalogRelease;
import '../update/update_config.dart' show customBuildNumber, forkUpdateRepo, updateMirrorOrigin, updateRepo;

/// Build-time app metadata.
///
/// There is no package_info plugin in the dependency set, so the version is a
/// constant kept in sync with `pubspec.yaml` (checked by tooling tests). Release builds can
/// override it with `--dart-define=DSH_APP_VERSION=1.2.0+7`.
abstract final class AppInfo {
  static const version = String.fromEnvironment('DSH_APP_VERSION', defaultValue: '2.3.3+1');

  /// "1.0.0 (1)" for display.
  static String get displayVersion {
    final parts = version.split('+');
    return parts.length == 2 ? '${parts[0]} (${parts[1]})' : version;
  }

  /// This fork's repository and where its users report problems.
  static const forkRepo = forkUpdateRepo;
  static const forkUrl = 'https://github.com/$forkRepo';
  static const forkIssuesUrl = '$forkUrl/issues';

  /// The one version label every surface shows — settings hub, About,
  /// diagnostics: `2.3.3-custom · DSH 0.4.0-rc.1`. [installedName] is what
  /// the platform reports installed (the update state's current name, which
  /// already carries `-custom.<n>` for a numbered build); without it the
  /// compiled-in [version] and build sequence stand in. The DSH release is
  /// the slot catalog's, the engine release this build's seating table came
  /// from, so no surface can quote a different engine.
  static String versionLabel([String? installedName]) {
    var name = installedName ?? version.split('+').first;
    if (!name.contains('-custom')) {
      name = customBuildNumber > 0 ? '$name-custom.$customBuildNumber' : '$name-custom';
    }
    return '$name · DSH $slotCatalogRelease';
  }

  /// The app's name as the phone shows it: launcher, Recents, notifications, system
  /// settings, the licence page. Matches `android:label` in AndroidManifest.xml.
  static const name = 'DSH Go';

  /// The in-app wordmark: the drawer's lockup, the welcome page and the brand mark's
  /// spoken label.
  static const wordmark = 'DSH';

  /// Required wording: the app is built on DSH but is not an official DeepSeek product.
  /// Shown on the About and licence pages.
  static String get disclaimer => appL10n.stateAppDisclaimer;

  /// The line under the brand mark (welcome page, 关于 dsh-go).
  static String get slogan => appL10n.appSlogan;

  /// The only official download channels for DSH Go.
  static const officialRepo = updateRepo;
  static const officialRepoHost = 'github.com/$officialRepo';
  static const officialRepoUrl = 'https://github.com/$officialRepo';
  static const officialWebsiteHost = 'go.chimneys.ai';
  static const officialWebsiteUrl = updateMirrorOrigin;

  /// The original DSH Go author and their personal profiles, not project pages.
  static const author = 'ccch1mneyyy';
  static const authorWebsiteHost = 'chimneys.ai';
  static const authorWebsiteUrl = 'https://chimneys.ai';
  static const authorBilibiliName = 'ccchimneyyy';
  static const authorBilibiliUrl = 'https://b23.tv/9WBns6Y';
  static const authorXHandle = '@cccch1mneyyyy';
  static const authorXUrl = 'https://x.com/cccch1mneyyyy';
  static const authorGithubUrl = 'https://github.com/ccch1mneyyy';

  static const deepseekPlatform = 'https://platform.deepseek.com/api_keys';
  static const remoteConsole = 'https://dsh.r2049.cn/app';

  /// DSH Remote's upstream, credited under the DSH Remote card as its GitHub
  /// handle and name.
  static const remoteProject = 'liguobao/ds-harness-remote';
  static const remoteProjectUrl = 'https://github.com/$remoteProject';
}
