/// Where in-app updates come from. Everything network-facing about updates is
/// configured here; the conventions and trade-offs are in `docs/release.md`.
///
/// This fork checks only its own GitHub Releases ([forkUpdateRepo], the REST
/// `releases/latest`): its APKs are signed with the fork owner's key, so an
/// upstream release could never install over them. The upstream feed
/// (`dl.chimneys.ai/update.json`), beta channel, preview track and
/// release-file copy are therefore disabled in the shipped configuration
/// ([defaultUpdateSources]): a build-time override pointing at an upstream
/// update host ([updateDownloadOrigin], [updateMirrorOrigin]) is ignored
/// rather than restoring the parallel check or mirror-first download of
/// upstream-signed builds. Public accelerators remain a download fallback
/// for the fork's release files (everything they serve is SHA-256- and
/// signature-checked).
///
/// Build-time overrides (no code change needed; upstream update hosts are
/// ignored, see above):
/// - `--dart-define=DSH_UPDATE_CHANNEL=run` locks the build to a preview
///   track under the mirror/feed below (no GitHub or mirrors, and no feed
///   at all unless one of them names a non-upstream host);
/// - `--dart-define=DSH_BETA_CHANNEL_ORIGIN=https://example.com` moves the beta
///   channel (with `DSH_BETA_CHANNEL_TOKEN`; no origin = no channel);
/// - `--dart-define=DSH_UPDATE_MIRROR=https://example.com` adds a copy of
///   the release files (empty string = none, the default);
/// - `--dart-define=DSH_UPDATE_FEED=https://example.com/dsh/update.json`
///   asks another manifest in place of the copy's (empty string = none);
/// - `--dart-define=DSH_UPDATE_MIRRORS=https://a.example/,https://b.example/`
///   replaces the public GitHub accelerator list (empty string = none).
library;

/// The upstream repository. Not an update source any more; the community
/// list, star prompt and share links still point at it.
const updateRepo = 'ccch1mneyyy/dsh-go';

/// This fork's repository: where the releases the updater offers live,
/// tagged `v<upstream version>-custom.<n>` with an arm64 APK and
/// `SHA256SUMS` (no `update.json`).
const forkUpdateRepo = 'bj1995112/dsh-Go';

/// This build's fork sequence (`-custom.<n>`), compiled in by the release
/// workflow (`--dart-define=DSH_CUSTOM_BUILD=<n>`); 0 for a build that is
/// not a numbered custom release. The APK's versionName stays the bare
/// upstream version, so without this a hand-installed custom build reads
/// as the bare release and its own release looks like an update.
const customBuildNumber = int.fromEnvironment('DSH_CUSTOM_BUILD');

/// `releases/latest` of the REST API: tag, notes, assets with sizes and
/// SHA-256 digests. Unauthenticated: 60 requests per hour per IP.
final githubLatestApi = Uri.parse('https://api.github.com/repos/$forkUpdateRepo/releases/latest');

/// The latest release's page, for "open in browser".
final githubReleasesPage = Uri.parse('https://github.com/$forkUpdateRepo/releases/latest');

/// A file attached to the latest release. github.com redirects to the asset
/// CDN; not rate limited like the API and reachable through download mirrors.
Uri githubLatestAsset(String name) => Uri.parse('https://github.com/$forkUpdateRepo/releases/latest/download/$name');

/// A file attached to the release tagged [tag].
Uri githubReleaseAsset(String tag, String name) =>
    Uri.parse('https://github.com/$forkUpdateRepo/releases/download/$tag/$name');

/// The upstream share host (services/share-worker), which serves the
/// upstream beta channel under `/beta/`. Not an update source for this
/// fork; [defaultUpdateSources] ignores overrides pointing here.
const updateMirrorOrigin = 'https://go.chimneys.ai';

/// Upstream's public copy of its release files (an R2 bucket):
/// `/update.json` and `/download/<version>/<file>`. Not an update source
/// for this fork (upstream-signed builds cannot install over it);
/// [defaultUpdateSources] ignores overrides pointing here.
const updateDownloadOrigin = 'https://dl.chimneys.ai';

/// Hosts that serve upstream-signed updates. A shipped build must never
/// check or download from them, whatever the build-time overrides say.
const upstreamUpdateHosts = {'dl.chimneys.ai', 'go.chimneys.ai'};

/// [value] (a mirror/feed/channel-origin override), or '' when it points
/// at an upstream update host: such an override is ignored, not honoured.
/// Anything unparseable is left for the caller's own validation.
String forkSafeUpdateDefine(String value) {
  final host = Uri.tryParse(value.trim())?.host.toLowerCase();
  return host != null && upstreamUpdateHosts.contains(host) ? '' : value;
}

/// Standalone preview track (`DSH Run`, package `...dsh_app.run`): serves its
/// own manifest at `/run/update.json` and files under `/run/<version>/`.
const runUpdateChannel = 'run';
const runUpdateFeedPath = '/run/$updateManifestName';

/// The beta channel: `<origin>/beta/update.json` and `<origin>/beta/<version>/<file>`,
/// both behind `Authorization: Bearer <token>`. The token is compiled into beta
/// builds; it only ever goes to [origin] over HTTPS, under `/beta/` (dart:io
/// also drops it on a redirect to another origin).
class UpdateChannel {
  UpdateChannel._(this.origin, this.token);

  /// Null when [token] is empty or [origin] isn't an HTTPS origin (plain HTTP
  /// only for a loopback test server).
  static UpdateChannel? tryCreate({required String token, required String origin}) {
    final t = token.trim();
    final uri = Uri.tryParse(origin.trim().replaceFirst(RegExp(r'/+$'), ''));
    if (t.isEmpty || uri == null || uri.host.isEmpty || (uri.path.isNotEmpty && uri.path != '/')) return null;
    final loopback = uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) return null;
    return UpdateChannel._(uri.replace(path: ''), t);
  }

  final Uri origin;
  final String token;

  static const endpointId = 'beta';

  Uri get manifest => origin.replace(path: '/beta/$updateManifestName');

  /// Whether [url] is one of the channel's files, i.e. may carry the token.
  bool covers(Uri url) =>
      url.scheme == origin.scheme &&
      url.host == origin.host &&
      url.port == origin.port &&
      url.path.startsWith('/beta/') &&
      !url.path.contains('/../');

  Map<String, String> get headers => {'authorization': 'Bearer $token'};

  @override
  String toString() => 'UpdateChannel <$origin>';
}

/// A way to reach github.com release files. [prefix] null is GitHub itself;
/// otherwise a "prefix + full URL" accelerator (`https://ghfast.top/https://github.com/…`).
/// With [releases] it is a copy of the release files instead:
/// `…/releases/download/v<version>/<file>` → `<releases><version>/<file>`.
class UpdateMirror {
  const UpdateMirror({required this.id, required this.label, this.prefix, this.releases});

  final String id;

  /// Shown under the download progress ("经由 ghfast.top").
  final String label;
  final String? prefix;

  /// Base URL of a self-hosted copy of tagged release files, ending in `/`.
  final String? releases;

  static const github = UpdateMirror(id: 'github', label: 'GitHub');

  /// A self-hosted copy of the release files at [origin].
  static UpdateMirror selfHosted(String origin) {
    final base = origin.endsWith('/') ? origin.substring(0, origin.length - 1) : origin;
    return UpdateMirror(id: 'dshgo', label: Uri.tryParse(base)?.host ?? base, releases: '$base/download/');
  }

  /// Rewrites a github.com URL to go through this mirror. URLs on other hosts
  /// (a self-hosted CDN) are not touched: the result is null. A copy of the
  /// release files only has tagged releases' files (not `releases/latest`).
  Uri? rewrite(Uri url) {
    if (url.host != 'github.com') return null;
    if (releases case final base?) {
      final segments = url.pathSegments;
      final repo = forkUpdateRepo.split('/');
      final tagged =
          segments.length == 6 &&
          segments[0] == repo[0] &&
          segments[1] == repo[1] &&
          segments[2] == 'releases' &&
          segments[3] == 'download' &&
          segments[4].startsWith('v') &&
          segments[4].length > 1;
      if (!tagged) return null;
      return Uri.parse('$base${Uri.encodeComponent(segments[4].substring(1))}/${Uri.encodeComponent(segments[5])}');
    }
    if (prefix == null) return url;
    return Uri.parse('$prefix$url');
  }
}

/// Public GitHub accelerators, tried in order after any self-hosted copy and GitHub
/// itself. They come and go (domains change every few months, and some answer
/// 403 to whole networks); everything they serve is checked against the
/// release's SHA-256 and, at install time, against the installed app's
/// signing key.
const publicMirrors = [
  UpdateMirror(id: 'ghfast', label: 'ghfast.top', prefix: 'https://ghfast.top/'),
  UpdateMirror(id: 'gh-proxy', label: 'gh-proxy.com', prefix: 'https://gh-proxy.com/'),
];

const _unset = '\u0000';
// No copy of the release files by default: the fork has none, and upstream's
// copy must not offer upstream-signed builds. A define naming a non-upstream
// host opts in; one naming an upstream host is ignored (forkSafeUpdateDefine).
const _mirrorDefine = String.fromEnvironment('DSH_UPDATE_MIRROR');
const _feedDefine = String.fromEnvironment('DSH_UPDATE_FEED', defaultValue: _unset);
const _mirrorsDefine = String.fromEnvironment('DSH_UPDATE_MIRRORS', defaultValue: _unset);
const _channelDefine = String.fromEnvironment('DSH_UPDATE_CHANNEL');
const _betaTokenDefine = String.fromEnvironment('DSH_BETA_CHANNEL_TOKEN');
// No default beta origin: upstream's (updateMirrorOrigin) must not be asked.
const _betaOriginDefine = String.fromEnvironment('DSH_BETA_CHANNEL_ORIGIN');

/// Whether this build is pinned to the standalone `DSH Run` preview track.
bool get isRunUpdateChannel => _channelDefine.trim().toLowerCase() == runUpdateChannel;

/// The configuration the app ships with (see the library comment for
/// overrides): the fork's GitHub Releases API only — no upstream feed, beta
/// channel or preview track, no `update.json` manifest (the fork publishes
/// none), accelerators kept as a download fallback. Overrides naming an
/// upstream update host are dropped here, so no define combination can
/// restore checking or downloading upstream-signed builds.
UpdateSources defaultUpdateSources() => buildUpdateSources(
  mirror: forkSafeUpdateDefine(_mirrorDefine),
  feed: _feedDefine == _unset ? (isRunUpdateChannel ? null : '') : forkSafeUpdateDefine(_feedDefine),
  accelerators: _mirrorsDefine == _unset ? null : _mirrorsDefine,
  updateChannel: _channelDefine,
  channelToken: _betaTokenDefine,
  channelOrigin: forkSafeUpdateDefine(_betaOriginDefine),
  githubManifest: false,
);

/// [defaultUpdateSources] from the defines' values: [mirror] is the origin of
/// a copy of the release files ('' = none, the default); [feed] another
/// manifest to ask (null = the mirror's, '' = none); [accelerators] a comma
/// list replacing [publicMirrors] (null = keep them); [updateChannel] `'run'`
/// pins updates strictly to `<mirror>/run/update.json` (no GitHub, no
/// mirrors, no beta token; no mirror or feed = no source at all);
/// [channelToken] turns on the beta channel at [channelOrigin] (either ''
/// = off); [githubManifest] asks the releases' `update.json` endpoints too
/// (off by default: the fork publishes none, so the API alone answers).
/// The defaults are the fork's shipped arrangement; naming a mirror, feed
/// or channel explicitly is a deliberate self-hosted setup, which is why
/// the upstream-host guard lives in [defaultUpdateSources], not here.
UpdateSources buildUpdateSources({
  String mirror = '',
  String? feed,
  String? accelerators,
  String updateChannel = '',
  String channelToken = '',
  String channelOrigin = '',
  bool githubManifest = false,
}) {
  final origin = mirror.trim().replaceFirst(RegExp(r'/+$'), '');
  if (updateChannel.trim().toLowerCase() == runUpdateChannel) {
    final runFeedUrl = feed ?? (origin.isEmpty ? '' : '$origin$runUpdateFeedPath');
    return UpdateSources(
      channel: null,
      feed: runFeedUrl.isEmpty ? null : Uri.tryParse(runFeedUrl),
      useGithubApi: false,
      mirrors: const [],
    );
  }
  final own = origin.isEmpty ? null : UpdateMirror.selfHosted(origin);
  final public = accelerators == null
      ? publicMirrors
      : [
          for (final (i, prefix) in accelerators.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).indexed)
            UpdateMirror(id: 'custom$i', label: Uri.tryParse(prefix)?.host ?? prefix, prefix: prefix),
        ];
  final feedUrl = feed ?? (origin.isEmpty ? '' : '$origin/$updateManifestName');
  return UpdateSources(
    channel: UpdateChannel.tryCreate(token: channelToken, origin: channelOrigin),
    feed: feedUrl.isEmpty ? null : Uri.tryParse(feedUrl),
    mirrors: [?own, UpdateMirror.github, ...public],
    useGithubManifest: githubManifest,
  );
}

/// How a metadata endpoint answers.
enum EndpointKind {
  /// GitHub REST `releases/latest` JSON.
  githubApi,

  /// An `update.json` manifest (release asset or self-hosted feed).
  manifest,
}

/// One place to ask "what is the latest release?".
class UpdateEndpoint {
  const UpdateEndpoint({
    required this.id,
    required this.kind,
    required this.url,
    required this.mirrorId,
    this.headers = const {},
  });

  /// Stable id, used to remember a working accelerator for equal versions.
  final String id;
  final EndpointKind kind;
  final Uri url;

  /// Mirror the endpoint goes through; downloads prefer the same one.
  final String? mirrorId;

  /// Sent with the request (the beta channel's token). Never printed.
  final Map<String, String> headers;

  bool get isAccelerator => mirrorId != null && mirrorId != UpdateMirror.github.id;

  @override
  String toString() => '$id <$url>';
}

/// A GitHub accelerator takes a complete https://github.com/... URL after
/// the prefix. Never store embedded credentials, target URLs or query strings.
String? normalizeUpdateProxy(String input) {
  final raw = input.trim();
  try {
    final uri = Uri.parse(raw);
    if (!uri.isScheme('https') ||
        uri.host.isEmpty ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.authority.contains('@') ||
        uri.hasQuery ||
        uri.hasFragment ||
        RegExp(r'[\s\\]').hasMatch(raw)) {
      return null;
    }
    if (RegExp(r'https?://', caseSensitive: false).hasMatch(uri.pathSegments.join('/'))) return null;
    return '${uri.toString().replaceFirst(RegExp(r'/+$'), '')}/';
  } on FormatException {
    // The port and percent-encoded path segments can fail on first access.
    return null;
  }
}

/// One preference value keeps the previous custom address when switching modes.
class UpdateSourcePreference {
  const UpdateSourcePreference({this.id = 'auto', this.customPrefix});

  final String id;
  final String? customPrefix;

  List<String> get stored => [id, customPrefix ?? ''];

  static UpdateSourcePreference restore(List<String>? value, UpdateSources sources) {
    if (value == null || value.length != 2) return const UpdateSourcePreference();
    final prefix = normalizeUpdateProxy(value.last);
    final id = value.first;
    final known = id == 'official' || (id == 'custom' && prefix != null) || sources.accelerators.any((m) => m.id == id);
    return UpdateSourcePreference(id: known ? id : 'auto', customPrefix: prefix);
  }

  UpdateMirror? proxy(UpdateSources sources) {
    if (id != 'custom') return sources.accelerators.where((m) => m.id == id).firstOrNull;
    final prefix = normalizeUpdateProxy(customPrefix ?? '');
    return prefix == null ? null : UpdateMirror(id: id, label: Uri.parse(prefix).host, prefix: prefix);
  }
}

/// The ordered list of update sources.
///
/// Metadata ties prefer the beta channel, then the configured feed, then GitHub, then
/// accelerators. A previously selected accelerator wins ties among accelerators.
/// Downloads use the asset URL and its configured mirrors as before.
class UpdateSources {
  const UpdateSources({
    this.channel,
    this.feed,
    this.useGithubApi = true,
    this.mirrors = const [UpdateMirror.github],
    this.useGithubManifest = true,
  });

  final UpdateChannel? channel;
  final Uri? feed;
  final bool useGithubApi;
  final List<UpdateMirror> mirrors;
  final String? selectedProxy;

  Iterable<UpdateMirror> get accelerators => mirrors.where((mirror) => mirror.prefix != null);
  bool get canChooseSource => mirrors.contains(UpdateMirror.github);

  UpdateSources withPreference(UpdateSourcePreference preference) {
    if (!canChooseSource || preference.id == 'auto') return this;
    final chosen = preference.proxy(this);
    if (chosen == null && preference.id != 'official') return this;
    return UpdateSources(
      channel: channel,
      feed: feed,
      useGithubApi: useGithubApi,
      mirrors: [?chosen, ...mirrors.where((m) => m.prefix == null)],
      selectedProxy: chosen?.id,
    );
  }

  /// Ask the releases' `update.json` (directly and through accelerators).
  /// False for the fork, which publishes none: the API alone answers.
  final bool useGithubManifest;

  List<UpdateEndpoint> metadataEndpoints({String? preferred}) {
    final manifests = [
      if (feed case final feed?) UpdateEndpoint(id: 'feed', kind: EndpointKind.manifest, url: feed, mirrorId: null),
      for (final mirror in useGithubManifest ? mirrors : const <UpdateMirror>[])
        if (mirror.rewrite(githubLatestAsset(updateManifestName)) case final url?)
          UpdateEndpoint(id: 'manifest:${mirror.id}', kind: EndpointKind.manifest, url: url, mirrorId: mirror.id),
    ];
    return [
      if (channel case final channel?)
        UpdateEndpoint(
          id: UpdateChannel.endpointId,
          kind: EndpointKind.manifest,
          url: channel.manifest,
          mirrorId: null,
          headers: channel.headers,
        ),
      ...manifests.where((e) => !e.isAccelerator),
      if (useGithubApi)
        UpdateEndpoint(id: 'api', kind: EndpointKind.githubApi, url: githubLatestApi, mirrorId: UpdateMirror.github.id),
      // api.github.com is often unreachable or rate-limited by shared IP;
      // the public accelerators proxy it too, so a check still answers.
      if (useGithubApi)
        for (final mirror in mirrors.where((m) => m.prefix != null))
          UpdateEndpoint(
            id: 'api:${mirror.id}',
            kind: EndpointKind.githubApi,
            url: Uri.parse('${mirror.prefix}$githubLatestApi'),
            mirrorId: mirror.id,
          ),
      ..._preferFirst(manifests.where((e) => e.isAccelerator).toList(), (e) => e.id == preferred),
    ];
  }

  /// Where to download [urls] from (the asset's own URL first, then any
  /// fallbacks), expanded through the mirrors with [preferredMirror] first.
  /// Non-GitHub URLs are used as they are; the beta channel's carry its token.
  List<DownloadUrl> downloadUrls(List<Uri> urls, {String? preferredMirror}) {
    final ordered = _preferFirst(mirrors, (m) => m.id == preferredMirror);
    final seen = <Uri>{};
    final out = <DownloadUrl>[];
    for (final url in urls) {
      if (url.host != 'github.com') {
        if (seen.add(url)) {
          final channel = this.channel;
          final headers = channel != null && channel.covers(url) ? channel.headers : const <String, String>{};
          out.add(DownloadUrl(url, mirrorId: null, label: url.host, headers: headers));
        }
        continue;
      }
      for (final mirror in ordered) {
        final rewritten = mirror.rewrite(url);
        if (rewritten != null && seen.add(rewritten)) {
          out.add(DownloadUrl(rewritten, mirrorId: mirror.id, label: mirror.label));
        }
      }
    }
    // A user-selected route wins over the cached mirror and a manifest's
    // CDN link. A beta download still goes to its authenticated endpoint first.
    if (selectedProxy case final id?) {
      return [
        ...out.where((u) => u.headers.isNotEmpty),
        ...out.where((u) => u.mirrorId == id),
        ...out.where((u) => u.headers.isEmpty && u.mirrorId != id),
      ];
    }
    return out;
  }

  static List<T> _preferFirst<T>(List<T> list, bool Function(T) test) {
    final i = list.indexWhere(test);
    if (i <= 0) return List.of(list);
    return [list[i], ...list.sublist(0, i), ...list.sublist(i + 1)];
  }
}

/// One candidate URL for a file download.
class DownloadUrl {
  const DownloadUrl(this.url, {required this.mirrorId, required this.label, this.headers = const {}});

  final Uri url;
  final String? mirrorId;
  final String label;

  /// Sent with every request for it (the beta channel's token). Never printed.
  final Map<String, String> headers;

  @override
  String toString() => url.toString();
}

/// Release asset names (docs/release.md).
const updateManifestName = 'update.json';
const checksumsName = 'SHA256SUMS';
