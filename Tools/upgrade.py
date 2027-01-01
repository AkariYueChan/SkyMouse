#!/usr/bin/env python3
"""校验 SkyMouse 发行包。只有指定 --install 才会替换当前应用。"""
import argparse
import ctypes
import datetime
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import stat
import subprocess
import sys
import tempfile
import zipfile
import zlib
from contextlib import contextmanager

TOOLS = Path(__file__).resolve().parent
ROOT = TOOLS.parent
ID = "local.skymouse.scrollbridge"
LOCK = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Application Support/SkyMouse/controller.lock"
APP = "SkyMouse.app"
MAIN = "Contents/MacOS/SkyMouse"
HELPER = "Contents/Helpers/SkyMouseRelaunch"
PLIST = "Contents/Info.plist"
FILES = {MAIN, HELPER, PLIST, "Contents/Resources/SkyMouse.icns", "Contents/_CodeSignature/CodeResources"}
DIRS = {str(p) for f in FILES for p in Path(f).parents}
LIMIT = 64 * 1024 * 1024


def require(ok, why):
    if not ok:
        raise ValueError(why)


def run(*args, cwd=None, source=None):
    result = subprocess.run(args, text=True, input=source, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            cwd=cwd, env=dict(os.environ, TMPDIR=str(cwd or TOOLS / "tmp"), LC_ALL="C"),
                            timeout=60)
    require(not result.returncode, result.stderr.strip() or f"{args[0]} 执行失败")
    return result.stdout + result.stderr


def read_file(path):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and 0 < info.st_size <= LIMIT,
            f"需要无链接、非空且不超过 64 MiB 的普通文件 {path}")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as f:
        data = f.read(LIMIT + 1)
        require(os.path.samestat(info, os.fstat(f.fileno())) and len(data) == info.st_size, "文件已更换")
        return data


def zip_payload(raw, *, backup=False):
    # A strict allowlist also excludes absolute paths, symlinks, case aliases and nested apps.
    result = {}
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        seen = set()
        require(len(z.filelist) <= 64 and sum(i.file_size for i in z.filelist) <= LIMIT, "压缩包过大")
        for item in z.filelist:
            name = item.filename
            require(name == item.orig_filename and name not in seen and not item.flag_bits & 1,
                    "压缩包内文件名重复、异常或已加密")
            seen.add(name)
            mode = item.external_attr >> 16
            require((stat.S_ISDIR(mode) if item.is_dir() else stat.S_ISREG(mode))
                    and item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED),
                    f"压缩包包含链接或不支持的文件 {name}")
            if backup and name.startswith("__MACOSX/") and ".." not in name.split("/"):
                # Pre-existing ditto backups contain AppleDouble metadata. Never extract it.
                continue
            require(name.startswith(APP + "/"), "ZIP 只允许包含 SkyMouse.app")
            rel = name[len(APP)+1:]
            if item.is_dir():
                require((not rel or rel[:-1] in DIRS - {"."}) and not item.file_size, "异常目录")
                continue
            require(rel in FILES and bool(mode & 0o111) == (rel in {MAIN, HELPER})
                    and not mode & 0o7022, f"未预期的路径或权限 {name}")
            result[rel] = z.read(item)
    require(FILES - {HELPER} <= result.keys(), "ZIP 缺少组件")
    return result


def snapshot(app):
    result = {}

    def visit(path):
        rel = str(path.relative_to(app))
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            require(rel in DIRS, f"应用中有未知目录 {rel}")
            for entry in path.iterdir():
                visit(entry)
        else:
            require(rel in FILES and bool(mode & 0o111) == (rel in {MAIN, HELPER})
                    and not mode & 0o7022, f"应用中存在未知文件、链接或异常权限 {rel}")
            result[rel] = read_file(path)
    visit(app)
    require(FILES - {HELPER} <= result.keys(), "应用不完整")
    return result


def version(files):
    info = plistlib.loads(files[PLIST])
    require(isinstance(info, dict) and info.get("CFBundleIdentifier") == ID and info.get("CFBundleExecutable") == "SkyMouse"
            and info.get("CFBundlePackageType") == "APPL", "应用标识或入口不匹配")
    pair = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    require(all(isinstance(s, str) and re.fullmatch(r"[0-9]{1,8}(?:\.[0-9]{1,8}){0,2}", s)
                for s in pair), "版本号无效")
    return pair


def numeric(value):
    return tuple(map(int, value.split("."))) + (0,) * (2 - value.count("."))


def verify(app, previous=None):
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    if (app / HELPER).exists():
        run("/usr/bin/codesign", "--verify", "--strict", app / HELPER)
    details = run("/usr/bin/codesign", "-dvvv", app).splitlines()
    require("Identifier=" + ID in details, "签名标识不匹配")
    if "Signature=adhoc" in details:
        require(previous is None, "不可从正式签名降为临时签名")
        return False
    run(TOOLS / "verify-signing.sh", "--distribution", app, *([previous] if previous else []))
    return True


# A fresh, read-only workspace query each time. Do not launch any candidate.
PROBE = """
import AppKit
let id = CommandLine.arguments[1], ws = NSWorkspace.shared
let running = ws.runningApplications.filter {
    !$0.isTerminated && ($0.bundleIdentifier == id || $0.bundleIdentifier == id + ".dev")
}.map { String($0.processIdentifier) }
let paths = ws.urlsForApplications(withBundleIdentifier: id).map { $0.path }
print(String(decoding: try JSONEncoder().encode([running, paths]), as: UTF8.self))
"""


def workspace(tmp):
    probe = tmp / "query"
    if not probe.exists():
        run("/usr/bin/xcrun", "swiftc", "-module-cache-path", tmp / "modules", "-o", probe, "-",
            cwd=tmp, source=PROBE)
    return json.loads(run(probe, ID, cwd=tmp))


def idle(root, app, tmp):
    def fail(error):
        raise error

    for folder, dirs, _ in os.walk(root, onerror=fail):
        for name in dirs:
            path = Path(folder) / name
            if name.lower().endswith(".app") and path != app:
                require(not path.is_symlink(), f"请检查项目内的应用链接 {path}")
                try:
                    identifier = plistlib.loads(read_file(path / PLIST)).get("CFBundleIdentifier")
                except FileNotFoundError:
                    continue
                require(identifier != ID, f"存在另一份可启动副本 {path}")
    pids, paths = workspace(tmp)
    require(not pids, "请先正常退出 SkyMouse，进程号 " + ", ".join(pids))
    for candidate in paths:
        # Do not stat, read or prompt for access to copies outside the project.
        require(Path(candidate) == app, f"系统已登记其他副本 {candidate}")
    commands = run("/bin/ps", "-axww", "-o", "comm=").splitlines()
    require(not any(c.endswith("/" + MAIN) or c.endswith("/" + HELPER) for c in commands),
            "SkyMouse 或重启助手仍在运行")


@contextmanager
def exclusive(lock):
    lock.parent.mkdir(mode=0o700, exist_ok=True)
    directory = os.open(lock.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory)
        require(info.st_uid == os.getuid() and not info.st_mode & 0o022, "锁目录权限异常")
        fd = os.open(lock.name, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
                     0o600, dir_fd=directory)
    finally:
        os.close(directory)
    try:
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_nlink == 1
                and not info.st_mode & 0o077, "运行锁无效")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def backup(output, old, tmp):
    release, build = version(old)
    name = f"SkyMouse-v{release}-{datetime.date.today():%Y%m%d}"
    # A release already archived on an earlier day does not need a second backup.
    for existing in output.glob(f"SkyMouse-v{release}-????????"):
        if existing.is_symlink() or (existing / build).is_symlink():
            continue
        if (existing / build / (existing.name + ".zip")).is_file():
            name = existing.name
            break
    folder = output / name / build
    for part in (folder.parent, folder):
        part.mkdir(exist_ok=True)
        require(stat.S_ISDIR(part.lstat().st_mode), "备份目录不能是链接")
    dest = folder / (name + ".zip")
    if not dest.exists():
        archive = tmp / "backup.zip"
        with zipfile.ZipFile(archive, "x") as z:
            for rel, data in old.items():
                item = zipfile.ZipInfo(APP + "/" + rel)
                item.external_attr = (stat.S_IFREG | (0o755 if rel in {MAIN, HELPER} else 0o644)) << 16
                z.writestr(item, data, zipfile.ZIP_DEFLATED)
        require(zip_payload(read_file(archive)) == old, "备份自检失败")
        with archive.open("rb") as f:
            os.fsync(f.fileno())
        os.link(archive, dest)
        archive.unlink()
    require(zip_payload(read_file(dest), backup=True) == old, f"已有同名备份不一致，停止升级 {dest}")
    return dest


def swap(a, b):
    # Darwin RENAME_SWAP atomically exchanges two existing directories on the same volume.
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if rename(os.fsencode(a), os.fsencode(b), 2) != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def upgrade(path, digest=None, install=False, *, root=ROOT, lock=LOCK):
    output = root / "Output"
    app = output / APP
    staging = root / "Tools/.build"
    require(all(stat.S_ISDIR(p.lstat().st_mode) for p in (output, app, root / "Tools", staging)),
            "项目目录或当前应用异常")
    path = Path(path).absolute()
    # Allow a symlink to the project root, never links inside Output.
    require(path.suffix.lower() == ".zip" and ".." not in path.parts, "请选择 Output 下的 ZIP")
    for directory in path.parents:
        require(not directory.is_symlink(), "不支持 Output 内的链接")
        if directory.name == "Output" and directory.resolve(strict=True) == output:
            break
    else:
        raise ValueError("只允许来自本项目 Output 的 ZIP")
    raw = read_file(path)
    sha = hashlib.sha256(raw).hexdigest()
    require(not install or digest, "安装时必须提供来源可信的 --sha256")
    require(digest is None or digest.lower() == sha, "ZIP 的 SHA-256 不符")
    files, old = zip_payload(raw), snapshot(app)
    new_v, new_b = version(files)
    old_v, old_b = version(old)
    require(numeric(new_v) >= numeric(old_v) and numeric(new_b) > numeric(old_b),
            "版本不能降级，构建号必须递增")
    require(HELPER in files and plistlib.loads(files[PLIST]).get("SkyMouseControllerLease") is True,
            "升级包缺少同路径重启助手或单实例标识，不能安装旧版存档")
    with tempfile.TemporaryDirectory(prefix="upgrade-", dir=staging) as temp:
        tmp = Path(temp)
        # No second .app, even for verification or rollback.
        candidate = tmp / "incoming"
        for rel, data in files.items():
            f = candidate / rel
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_bytes(data)
            f.chmod(0o755 if rel in {MAIN, HELPER} else 0o644)
        previous = app if verify(app) else None
        official = verify(candidate, previous)
        idle(root, app, tmp)
        print(f"v{old_v} ({old_b}) → v{new_v} ({new_b})，" +
              ("发行签名" if official else "本机临时签名，可能需重新授权") + f"\nSHA-256 {sha}")
        if not install:
            print("仅检查，未安装。")
            return
        with exclusive(lock):
            saved = backup(output, old, tmp)
            idle(root, app, tmp)
            require(snapshot(app) == old and snapshot(candidate) == files, "文件在校验中发生变动")
            swap(app, candidate)
            try:
                require(snapshot(app) == files and snapshot(candidate) == old, "交换后文件不匹配")
                verify(app, candidate if previous else None)
            except BaseException:
                try:
                    swap(app, candidate)
                except OSError as error:
                    # Keep the displaced directory intact if even the OS rollback fails.
                    rescue = Path(tempfile.mkdtemp(prefix="recovery-", dir=staging)) / "previous"
                    candidate.rename(rescue)
                    raise OSError(f"系统未能回退，原程序保留在 {rescue}，备份 {saved}") from error
                raise
            print(f"已升级 {app}\n原版备份 {saved}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--check", action="store_true", help="仅检查（默认）")
    action.add_argument("--install", action="store_true", help="备份后原子替换固定应用")
    parser.add_argument("--sha256", help="已核对来源的 ZIP 校验值，安装时必填")
    parser.add_argument("zip", type=Path)
    args = parser.parse_args()
    try:
        upgrade(args.zip, args.sha256, args.install)
    except (ValueError, OSError, zipfile.BadZipFile, zlib.error, plistlib.InvalidFileException,
            subprocess.TimeoutExpired) as error:
        sys.exit(f"升级停止，{error}")


if __name__ == "__main__":
    main()
