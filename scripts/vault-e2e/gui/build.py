"""Stage a camera-free macOS Simulator.app using the Vault checkout's launcher.

Use the offscreen window and Flutter-local gestures from Vault's Metal tests.
Only this disposable target has a Wallet test pipe. Never change the interactive
app, its bundle identity, the mobile tree or the pinned SDK in Wallet.
"""
import importlib.util
import os
from pathlib import Path
import platform
import plistlib
import shutil
import sys

HERE = Path(__file__).resolve().parent


def before(source, marker):
    if source.count(marker) != 1:
        raise ValueError("Unsupported Vault offscreen test host")
    return source.partition(marker)[0]


def build(tree, stage):
    if sys.platform != "darwin" or int(platform.mac_ver()[0].split(".")[0]) < 14:
        raise SystemExit("The Vault GUI requires macOS 14 or later.")
    os.umask(0o077)
    spec = importlib.util.spec_from_file_location("vault_gui", tree / "scripts/vault-gui.py")
    launcher = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(launcher)
    sdk = launcher.flutter_sdk()
    device = launcher.build_device()
    host = launcher.make_host(sdk, stage)
    runner = host / "macos/Runner"
    gui = launcher.GUI
    bundle_id = launcher.BUNDLE_ID + ".wallet-e2e"
    info = runner / "Info.plist"
    settings = plistlib.loads(info.read_bytes())
    settings.pop("NSCameraUsageDescription")
    settings["LSBackgroundOnly"] = True
    info.write_bytes(plistlib.dumps(settings))
    (runner / "Release.entitlements").write_bytes(plistlib.dumps({}))
    config = runner / "Configs/AppInfo.xcconfig"
    config.write_text(config.read_text().replace(launcher.BUNDLE_ID, bundle_id))
    nib = runner / "Base.lproj/MainMenu.xib"
    template = nib.read_text()
    if template.count('<window title=') != 1 or template.count('customClass="MainFlutterWindow"') != 1:
        raise ValueError("Unexpected macOS window template")
    nib.write_text(template.replace('<window title=', '<window visibleAtLaunch="NO" title=')
                   .replace('customClass="MainFlutterWindow"', 'customClass="OffscreenWindow"'))

    # The upstream test video source only plays one fixed sample. Keep its
    # actual offscreen window, replace that video source with Wallet pixels.
    window = before((gui / "test/OffscreenWindow.swift").read_text(), "final class VideoSource")
    window = window.replace("super.awakeFromNib()", """super.awakeFromNib()
        VideoSource.connect(contentViewController as! FlutterViewController)""")
    swift = [(gui / name).read_text() for name in (
        "BinaryQR.swift", "CameraBridge.swift", "MainFlutterWindow.swift", "test/SyntheticFrames.swift",
    )]
    (runner / "MainFlutterWindow.swift").write_text(
        "\n".join([*swift, window, (HERE / "WalletVideo.swift").read_text()])
    )

    # The offscreen Metal renderer can crash while sampling an external
    # texture as the scan ends. Preview the exact input PNG in Flutter.
    # Keep CameraBridge, Vision, scan state and all mobile screens intact.
    scan = host / "lib/desktop/scan.dart"
    source = scan.read_text()
    texture = "Texture(textureId: frame.texture)"
    if source.count(texture) != 1:
        raise ValueError("Unsupported Vault camera preview")
    scan.write_text("import 'wallet_preview.dart';\n" + source.replace(texture, "const WalletPreview()"))
    preview = scan.with_name("wallet_preview.dart")
    shutil.copyfile(HERE / "preview.dart.in", preview)

    # Reuse the upstream input implementation, excluding its file capture
    # routine and scripted fixture. No PNG or QR content is saved.
    upstream = before((gui / "test/offscreen.dart").read_text(), "Future<void> _run()")
    bindings = before(upstream, "Future<void> _capture(")
    bindings = "\n".join(line for line in bindings.splitlines() if not line.startswith("final _output ="))
    gestures = upstream[upstream.index("Future<Rect> _find("):]
    driver = (HERE / "driver.dart.in").read_text()
    target = "lib/wallet_e2e.dart"
    (host / target).write_text(driver.replace("// OFFSCREEN_HELPERS", bindings + "\n" + gestures))
    launcher.run(sdk / "dart", "analyze", "--fatal-infos", target, scan, preview, cwd=host)
    launcher.run(sdk / "flutter", "build", "macos", "--release", "--no-pub", "--target", target, cwd=host)
    app = host / "build/macos/Build/Products/Release" / launcher.BUNDLE.name
    built = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if (built.get("LSBackgroundOnly") is not True or built.get("CFBundleIdentifier") != bundle_id
            or "NSCameraUsageDescription" in built):
        raise ValueError("Refusing a foreground or camera-enabled Vault app")
    helper = app / "Contents/Helpers/vault-sim"
    helper.parent.mkdir(exist_ok=True)
    shutil.copy2(device, helper)
    launcher.run("codesign", "--force", "--sign", "-", helper)
    launcher.run("codesign", "--force", "--sign", "-", app)
    launcher.run("codesign", "--verify", "--strict", "--deep", app)
    app.rename(stage / app.name)


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
