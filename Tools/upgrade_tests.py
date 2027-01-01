#!/usr/bin/env python3
"""Isolated tests. Only fixture bundles below Tools/.build are signed or exchanged."""
import contextlib
import hashlib
import io
import os
from pathlib import Path
import plistlib
import shutil
import stat
import tempfile
import unittest
from unittest import mock
import zipfile

import upgrade as u


FAKE = "org.example.skymouse.UpgradeFixture"
QUERY = u.workspace


def fixture(app, build, *, identifier=FAKE, helper=False):
    # Copy a harmless local Mach-O fixture. No executable in a bundle is run.
    for path in (u.MAIN, "Contents/Resources/SkyMouse.icns", *([u.HELPER] if helper else [])):
        out = app / path
        out.parent.mkdir(parents=True, exist_ok=True)
        if path.endswith(".icns"):
            out.write_bytes(b"fixture")
        else:
            shutil.copyfile("/usr/bin/true", out)
            out.chmod(0o755)
            if path == u.HELPER:
                u.run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", out)
    (app / u.PLIST).write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=identifier, CFBundleExecutable="SkyMouse", CFBundlePackageType="APPL",
        CFBundleVersion=build, CFBundleShortVersionString="9.9", SkyMouseControllerLease=helper)))
    u.run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", app)


class Upgrades(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=u.TOOLS / ".build", prefix="upgrade-tests-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.lock = self.root / "private/controller.lock"
        (self.root / "Tools/.build").mkdir(parents=True)
        self.dest = self.root / "Output" / u.APP
        self.zip = self.root / "Output/update.zip"
        self.patch("ID", FAKE)
        self.probe = self.patch("workspace", return_value=([], [str(self.dest)]))
        fixture(self.dest, "13.9")
        self.original = u.snapshot(self.dest)
        self.package()

    def patch(self, name, *args, **kwargs):
        patcher = mock.patch.object(u, name, *args, **kwargs)
        self.addCleanup(patcher.stop)
        return patcher.start()

    def package(self, build="13.10", identifier=FAKE):
        with tempfile.TemporaryDirectory(dir=self.root / "Tools/.build") as stage:
            src = Path(stage) / "fixture"
            fixture(src, build, identifier=identifier, helper=True)
            self.candidate = u.snapshot(src)
            with zipfile.ZipFile(self.zip, "w", zipfile.ZIP_DEFLATED) as z:
                for rel in self.candidate:
                    z.write(src / rel, f"{u.APP}/{rel}")

    def execute(self, install=True, sha="compute", path=None):
        if sha == "compute":
            sha = hashlib.sha256(self.zip.read_bytes()).hexdigest()
        with contextlib.redirect_stdout(io.StringIO()):
            u.upgrade(path or self.zip, sha, install, root=self.root, lock=self.lock)

    def unchanged(self):
        self.assertEqual(u.snapshot(self.dest), self.original)
        self.assertEqual(list(self.root.rglob("*.app")), [self.dest])
        self.assertFalse(list((self.root / "Tools/.build").iterdir()))

    def test_read_only(self):
        self.execute(False, None)
        self.unchanged()
        self.assertFalse(self.lock.exists())
        self.assertEqual(list(self.root.rglob("*.zip")), [self.zip])

    def test_workspace_probe_with_fake_id(self):
        self.assertEqual(u.ID, FAKE)
        with tempfile.TemporaryDirectory(dir=self.root / "Tools/.build") as tmp:
            pids, paths = QUERY(Path(tmp))
            self.assertEqual(pids, [])
            self.assertIsInstance(paths, list)

    def test_install_backup_and_no_downgrade(self):
        self.execute()
        self.assertEqual(self.probe.call_count, 2)
        self.assertEqual(u.snapshot(self.dest), self.candidate)
        self.assertEqual(list(self.root.rglob("*.app")), [self.dest])
        old, = [p for p in self.root.rglob("*.zip") if p != self.zip]
        self.assertEqual(u.zip_payload(old.read_bytes()), self.original)
        installed = self.candidate
        for build in ["13.10.0", "13.9"]:
            self.package(build)
            with self.assertRaises(ValueError):
                self.execute()
        self.assertEqual(u.snapshot(self.dest), installed)

    def test_bad_hash_outside_links(self):
        for sha in [None, "0"*64]:
            with self.assertRaises(ValueError):
                self.execute(sha=sha)
        outside = self.root / "elsewhere.zip"
        shutil.copyfile(self.zip, outside)
        symlink = self.dest.parent / "link.zip"
        symlink.symlink_to(self.zip)
        for path in (outside, symlink):
            with self.assertRaises(ValueError):
                self.execute(path=path)
        os.link(self.zip, self.dest.parent / "other.zip")
        with self.assertRaises(ValueError):
            self.execute()
        self.unchanged()

    def test_running_late_process_and_busy_lock(self):
        self.probe.side_effect = [(["892"], []), ([], [str(self.root / "outside.app")]),
                                  ([], []), (["435"], [])]
        for _ in range(3):
            with self.assertRaises((ValueError, FileNotFoundError)):
                self.execute()
            self.unchanged()
        self.probe.side_effect = None
        with u.exclusive(self.lock):
            with self.assertRaises(BlockingIOError):
                self.execute()
        self.unchanged()

    def test_lock_link(self):
        self.lock.parent.mkdir(mode=0o700)
        self.lock.symlink_to(self.zip)
        with self.assertRaises(OSError):
            self.execute()
        self.assertEqual(u.zip_payload(self.zip.read_bytes()), self.candidate)
        self.unchanged()

    def test_helper_required_and_signed(self):
        for data in [None, b"not signed"]:
            with zipfile.ZipFile(self.zip, "w") as z:
                for path, original in self.candidate.items():
                    if path == u.HELPER and data is None:
                        continue
                    item = zipfile.ZipInfo(u.APP + "/" + path)
                    item.external_attr = (stat.S_IFREG | (0o755 if path in {u.MAIN, u.HELPER} else 0o644)) << 16
                    z.writestr(item, data if path == u.HELPER else original)
            with self.assertRaises(ValueError):
                self.execute()
            self.unchanged()

    def test_existing_duplicate(self):
        other = self.root / "old.app"
        shutil.copytree(self.dest, other)
        with self.assertRaisesRegex(ValueError, "可启动副本"):
            self.execute()
        self.assertEqual(u.snapshot(other), self.original)
        self.assertEqual(u.snapshot(self.dest), self.original)

    def test_foreign_id_and_signature(self):
        self.package(identifier="org.example.skymouse.wrong")
        with self.assertRaisesRegex(ValueError, "应用标识"):
            self.execute()
        self.package()
        with zipfile.ZipFile(self.zip, "w") as z:
            for path, data in self.candidate.items():
                item = zipfile.ZipInfo(u.APP + "/" + path)
                item.external_attr = (stat.S_IFREG | (0o755 if path in {u.MAIN, u.HELPER} else 0o644)) << 16
                z.writestr(item, b"tampered" if path.endswith(".icns") else data)
        with self.assertRaises(ValueError):
            self.execute()
        with self.assertRaisesRegex(ValueError, "正式签名"):
            u.verify(self.dest, previous=self.dest)
        self.unchanged()

    def test_zip_boundaries(self):
        raw = self.zip.read_bytes()
        for name, mode in [("/file", stat.S_IFREG), ("SkyMouse.app/../file", stat.S_IFREG),
                           ("SkyMouse.app/Contents/link", stat.S_IFLNK), ("other.app/file", stat.S_IFREG)]:
            with self.subTest(name=name):
                self.zip.write_bytes(raw)
                item = zipfile.ZipInfo(name)
                item.external_attr = (mode | 0o644) << 16
                with zipfile.ZipFile(self.zip, "a") as z:
                    z.writestr(item, b"test")
                with self.assertRaises(ValueError):
                    self.execute()
                self.unchanged()

    def test_rollback_and_backup_reuse(self):
        real = u.verify
        with mock.patch.object(u, "verify", side_effect=[False, False, ValueError("post-check")]):
            with self.assertRaisesRegex(ValueError, "post-check"):
                self.execute()
        self.unchanged()
        path, = [p for p in self.root.rglob("*.zip") if p != self.zip]
        stat_before = path.stat()
        real(self.dest)
        self.execute()
        self.assertTrue(os.path.samestat(stat_before, path.stat()))
        self.assertEqual(u.snapshot(self.dest), self.candidate)

    def test_existing_backup_mismatch(self):
        saved = u.backup(self.dest.parent, self.original, self.root / "Tools/.build")
        saved.write_bytes(b"bad archive")
        with self.assertRaises(zipfile.BadZipFile):
            self.execute()
        self.assertEqual(saved.read_bytes(), b"bad archive")
        self.unchanged()


if __name__ == "__main__":
    unittest.main()
