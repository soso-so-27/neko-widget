"""Reject Meta SDK collection in the host and both extensions, including signed builds."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "NekoWidget.xcodeproj"
EXTENSIONS = ("NekoWidgetWidget", "NekoWidgetShareExtension")
FORBIDDEN = re.compile(r"FBSDK|FBAEM|Facebook(?:Core|Login|Share|SDK)|facebook-ios-sdk|"
                       r"META_(?:APP_ID|CLIENT_TOKEN)|AppTrackingTransparency|ATTrackingManager|"
                       r"ASIdentifierManager|requestTrackingAuthorization|advertisingIdentifier|"
                       r"\bAppEvents\b", re.I)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def check_plist(info):
    require(not any(k.startswith(("Facebook", "FBSDK", "NSUserTracking")) for k in info),
            "Unexpected Meta settings or ATT prompt")
    # Apple's aggregate attribution configuration is unchanged.
    require(info["SKAdNetworkItems"] == [
        {"SKAdNetworkIdentifier": "v9wttpbfk9.skadnetwork"},
        {"SKAdNetworkIdentifier": "n38lu8286q.skadnetwork"},
    ], "Unexpected SKAdNetwork configuration")


def check_sources():
    pbx = (PROJECT / "project.pbxproj").read_text(encoding="utf-8")
    require(not FORBIDDEN.search(pbx), "Unexpected advertising SDK link")
    require("XCRemoteSwiftPackageReference" not in pbx and "XCSwiftPackageProductDependency" not in pbx,
            "Review new package dependencies before linking them")
    pins = PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    require(not pins.exists() or not FORBIDDEN.search(pins.read_text()), "Stale Meta package")
    check_plist(read_plist(ROOT / "NekoWidget/Info.plist"))
    for config in ROOT.glob("Config*.xcconfig"):
        require(not FORBIDDEN.search(config.read_text(encoding="utf-8")), "Meta setting in " + config.name)
    for name in EXTENSIONS:
        keys = read_plist(ROOT / name / "Info.plist")
        require(not any(k.startswith(("Facebook", "FBSDK", "SKAdNetwork", "NSUserTracking")) for k in keys), name)
    for folder in ("NekoWidget", "Shared", *EXTENSIONS):
        for path in (ROOT / folder).rglob("*"):
            if path.suffix in (".swift", ".m", ".h", ".mm"):
                require(not FORBIDDEN.search(path.read_text(encoding="utf-8")), "Unexpected tracking API in " + path.name)


def check_product(app):
    check_plist(read_plist(app / "Info.plist"))
    extensions = list(app.rglob("*.appex"))
    require({"NekoWidgetWidgetExtension.appex", "NekoWidgetShareExtension.appex"} <= {p.name for p in extensions},
            "Expected both shipping extensions")
    for product in [app, *extensions]:
        info = read_plist(product / "Info.plist")
        require(not any(k.startswith(("Facebook", "FBSDK", "NSUserTracking")) for k in info), product.name)
        binary = product / info["CFBundleExecutable"]
        linked = subprocess.check_output(["otool", "-L", binary], text=True).splitlines()[1:]
        require(linked and not FORBIDDEN.search("\n".join(linked)), "Advertising SDK linked in " + product.name)
        require(not any(p.name.startswith(("FBSDK", "FBAEM", "Facebook")) for p in product.rglob("*")),
                "Meta embedded in " + product.name)


def check_synthetic_app(app):
    check_product(app)
    info = read_plist(app / "Info.plist")
    require(info.get("CFBundleSupportedPlatforms") == ["iPhoneSimulator"], "Expected a Simulator app")
    domains = info["NSAppTransportSecurity"]["NSPinnedDomains"]
    for name in ("facebook.com", "facebook.net", "fbcdn.net", "fb.gg"):
        require(domains[name] == {"NSIncludesSubdomains": True, "NSPinnedCAIdentities": [
            {"SPKI-SHA256-BASE64": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}]}, "Missing synthetic TLS block")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--synthetic-app", type=Path)
    args = parser.parse_args()
    if args.synthetic_app:
        check_synthetic_app(args.synthetic_app)
    else:
        check_sources()
    print("Meta SDK checks passed")
