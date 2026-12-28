import 'errors.dart';
import 'plugins_api.dart' show compareSemver;
import 'session_api.dart' show DshClient;

/// Only evidence that this exact Remote endpoint has no active export.
/// Permission, service lifecycle, protocol and business failures stay visible.
bool isRemoteEndpointAbsent(Object error, String endpoint) => switch (error) {
  DshHttpException(statusCode: 404) => true,
  DshRemoteException(code: 'gateway/invocation-unavailable', :final details) => details['endpoint'] == endpoint,
  _ => false,
};

/// Wire args naming one file or directory of a Session for the
/// `workspaceFiles/*` methods (and the bridge's binary-read open, which
/// forwards them to `workspaceFiles/readBytes`).
///
/// DSH 0.4 (`dsh-api-workspace-files` 0.4.0-rc.1) takes
/// `location: {hostId?, path}` and refuses a non-absolute `location.path`
/// with `gateway/bad-request`; 0.3 and older take a bare `path`, absolute
/// or relative to the workspace root (the root itself as `.`, never '').
/// [path] must therefore already be absolute for a 0.4 Host: callers join
/// relative paths onto the Session's cwd/workspace root first.
///
/// A known pre-0.4 [hostVersion] (the tunnel's authenticated
/// `harnessVersion`) keeps the legacy shape. No version evidence — the
/// HTTP carrier, whose Host is the bundled/local 0.4-line engine — uses
/// the 0.4 shape.
Map<String, Object?> workspaceFileWireArgs(String sessionId, String path, {required String? hostVersion}) => {
  'workspaceFileScopeId': sessionId,
  if (hostVersion != null && compareSemver(hostVersion, '0.4.0-0') < 0)
    'path': path.isEmpty ? '.' : path
  else
    'location': {'path': path},
};

extension OptionalEndpointSupport on DshClient {
  /// [workspaceFileWireArgs] for this client's Host.
  Map<String, Object?> workspaceFileArgs(String sessionId, String path) =>
      workspaceFileWireArgs(sessionId, path, hostVersion: carrier.hostVersion);

  /// Only opt-in features may treat a refusal by the tunnel itself as
  /// absence. The same code inside a Gateway result can be a business error.
  bool isOptionalEndpointAbsent(Object error, String endpoint) =>
      isRemoteEndpointAbsent(error, endpoint) ||
      (carrier.kind == 'remote-relay' &&
          error is DshRemoteException &&
          error.code == 'METHOD_NOT_ALLOWED' &&
          error.details['remote'] == true &&
          error.details['endpoint'] == endpoint);
}
