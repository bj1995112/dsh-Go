#!/usr/bin/env python3
"""Pack the in-repo dsh-media plugin into the app's bundled archive.

The published @ccch1mneyyy/dsh-media on npm caps its DSH peer ranges below
0.4, and this fork cannot publish a widened release under the author's npm
scope. So the app ships runtime/media/dsh-media (ranges already widened for
0.4) as assets/media/dsh-media.tgz and installs it through the same local
archive path as a user-picked .tgz (LocalPluginArchive + installBundle).

Re-run after any change under runtime/media/dsh-media:

    python3 tooling/pack-dsh-media.py

The archive follows the npm tarball layout LocalPluginArchive validates:
every entry under `package/`, `package/package.json` carrying name, version
and `dsh.bundle`. Contents are exactly package.json's `files` list plus
package.json itself (npm always includes it). Output is deterministic
(sorted entries, zeroed mtimes/owners) so unchanged inputs give identical
bytes.
"""

import gzip
import io
import json
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "runtime" / "media" / "dsh-media"
OUT = ROOT / "app" / "assets" / "media" / "dsh-media.tgz"


def main() -> None:
    manifest = json.loads((SRC / "package.json").read_text(encoding="utf-8"))
    if not isinstance(manifest.get("dsh", {}).get("bundle"), dict):
        raise SystemExit("package.json lacks dsh.bundle; LocalPluginArchive would reject it")
    names = ["package.json", *manifest["files"]]
    missing = [n for n in names if not (SRC / n).is_file()]
    if missing:
        raise SystemExit(f"files listed in package.json but missing on disk: {missing}")

    OUT.parent.mkdir(parents=True, exist_ok=True)
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w", format=tarfile.PAX_FORMAT) as tar:
        for name in sorted(set(names)):
            data = (SRC / name).read_bytes()
            info = tarfile.TarInfo(f"package/{name}")
            info.size = len(data)
            info.mtime = 0
            info.uid = info.gid = 0
            info.uname = info.gname = ""
            info.mode = 0o644
            tar.addfile(info, io.BytesIO(data))
    OUT.write_bytes(gzip.compress(buffer.getvalue(), compresslevel=9, mtime=0))
    print(f"{OUT.relative_to(ROOT)}: {manifest['name']}@{manifest['version']}, "
          f"{len(set(names))} files, {OUT.stat().st_size} bytes")


if __name__ == "__main__":
    main()
