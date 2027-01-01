#!/usr/bin/env python3
"""Compare game control sources and mixed-file sections to the exported build 10.1 baseline."""
import hashlib
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
BASELINE = TOOLS / "Core101.sha256"


def sections(root):
    # These are the sixteen complete game input and visual detection files.
    for name in (
        "Motion", "Delivery", "ButtonKeys", "Zoom", "ExternalMouse", "GameFrame",
        "PanelOutput", "LivePanels", "DialogDetector", "MenuDetector", "FriendDetector",
        "EditorProbe", "ReturnPolicy", "CursorVisibility", "FullScreenEdge", "Bridge",
    ):
        file = name + ".swift"
        yield file, (root / file).read_bytes()

    # The rest are embedded alongside the window/permission UI. Compare bytes
    # including whitespace and comments, without shelling out or normalizing.
    app = (root / "SkyMouse.swift").read_bytes()
    yield "SkyMouse.swift#Preferences", app[:app.index(b"\n}\n") + 3]
    yield "SkyMouse.swift#GameWindow", app[app.index(b"    @objc private func gameChanged"):app.index(b"    func refreshMenu()")]
    settings = (root / "SettingsPanel.swift").read_bytes()
    yield "SettingsPanel.swift#Controls", settings[settings.index(b"    private func group<"):settings.index(b"    @ViewBuilder private var diagnostics:")]
    yield "SettingsPanel.swift#GameTests", settings[settings.index('        group("在游戏里测试")'.encode()):]
    access = (root / "SetupAccess.swift").read_bytes()
    yield "SetupAccess.swift#Checks", access[access.index(b"    var pane: String"):]
    startup = (root / "Startup.swift").read_bytes()
    yield "Startup.swift#LaunchPolicy", startup[startup.index(b"struct LaunchPolicy"):startup.index(b"@MainActor\nfinal class LoginSettings")]


def hashes(root):
    return {key: hashlib.sha256(data).hexdigest() for key, data in sections(root)}


def main():
    expected = {}
    for line in BASELINE.read_text().splitlines():
        digest, key = line.split()
        expected[key] = digest
    actual = hashes(TOOLS)
    different = sorted(k for k in set(expected) | set(actual) if actual.get(k) != expected.get(k))
    if different:
        raise SystemExit("与 10.1 源码不同\n" + "\n".join(different))
    print("与构建 10.1 一致，16 份完整文件和 6 段共用源码均通过 SHA-256 比对。")


if __name__ == "__main__":
    main()
