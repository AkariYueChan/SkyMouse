#!/usr/bin/env python3
"""Package a local SkyMouse build without copying machine-specific ZIP headers."""
import argparse
import hashlib
import io
import stat
import zipfile
from pathlib import Path

from upgrade import APP, FILES, HELPER, MAIN, read_file, version, zip_payload


def repack(source):
    files = zip_payload(read_file(source))
    version(files)
    if set(files) != FILES:
        raise ValueError("Expected the main program, relaunch helper, icon, plist and signature.")
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as out:
        for rel, content in sorted(files.items()):
            # New headers have a fixed epoch and no extra fields, comments, UID or GID.
            entry = zipfile.ZipInfo(f"{APP}/{rel}", date_time=(1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            mode = 0o755 if rel in {MAIN, HELPER} else 0o644
            entry.external_attr = (stat.S_IFREG | mode) << 16
            out.writestr(entry, content, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    result = buf.getvalue()
    if files != zip_payload(result):
        raise ValueError("App contents changed while packaging.")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="Archive produced by build.sh --stage")
    parser.add_argument("output", type=Path, help="New ZIP, e.g. SkyMouse.zip")
    args = parser.parse_args()
    data = repack(args.input)
    with args.output.open("xb") as new:
        new.write(data)
    print(f"{hashlib.sha256(data).hexdigest()}  {args.output.name}")


if __name__ == "__main__":
    main()
