"""The owner's 2026-12-09 exception covers only FacebookCore in the host app."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess


ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "NekoWidget.xcodeproj"
URL = "https://github.com/facebook/facebook-ios-sdk"
VERSION = "18.0.3"
REVISION = "8c90832bf2302d9ecd0d23cb63b81f1fb9a36497"
CORE_MANIFEST = "1da904af230ebf7253c2778dbed8077f9977556248f31055774ead4ed7a81022"
EXTENSIONS = ("NekoWidgetWidget", "NekoWidgetShareExtension")
DELEGATE = ROOT / "NekoWidget/Services/MomentBackgroundRefreshService.swift"
FLAGS = {
    "FacebookAutoLogAppEventsEnabled": True,
    "FacebookAdvertiserIDCollectionEnabled": False,
    "FBSDKAutoLogMetaDataEnabled": False,
    "FBSDKAutoLogProductImprovementEnabled": False,
    "FBSDKAemAutoSetupEnabled": False,
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def check_plist(info):
    for key, value in FLAGS.items():
        require(info.get(key) is value, key)
    require(info["FacebookDisplayName"] == "ねこのまど", "Wrong Meta app name")
    require("NSUserTrackingUsageDescription" not in info, "Unexpected ATT prompt")
    require(info["SKAdNetworkItems"] == [
        {"SKAdNetworkIdentifier": "v9wttpbfk9.skadnetwork"},
        {"SKAdNetworkIdentifier": "n38lu8286q.skadnetwork"},
    ], "Unexpected SKAdNetwork configuration")


def check_project():
    pbx = (PROJECT / "project.pbxproj").read_text(encoding="utf-8")
    # Inspect the host target and its actual Frameworks phase. Count every
    # occurrence of each edge so a second target cannot reuse it unnoticed.
    pbx = re.sub(r"/\*.*?\*/", "", pbx, flags=re.S)
    objects = dict(re.findall(r"(?ms)^\t\t([A-F0-9]{24})\s*=\s*\{(.*?)(?:^\t\t\};|\};$)", pbx))
    def only(kind, marker):
        matches = [(key, body) for key, body in objects.items()
                   if f"isa = {kind};" in body and marker in body]
        require(len(matches) == 1, f"Expected one {kind} containing {marker}")
        return matches[0]

    package, spec = only("XCRemoteSwiftPackageReference", URL)
    require(pbx.count("isa = XCRemoteSwiftPackageReference;") == 1, "Unexpected remote package")
    require("kind = exactVersion;" in spec and f"version = {VERSION};" in spec, "SDK pin changed")
    product, dep = only("XCSwiftPackageProductDependency", "productName = FacebookCore;")
    require(pbx.count("isa = XCSwiftPackageProductDependency;") == 1 and package in dep, "Unexpected product")
    link, _ = only("PBXBuildFile", product)
    phase, _ = only("PBXFrameworksBuildPhase", link)
    _, host = only("PBXNativeTarget", "productType = \"com.apple.product-type.application\";")
    require(product in host and phase in host, "FacebookCore must be linked to the app")
    require(pbx.count(product) == 3 and pbx.count(link) == 2 and pbx.count(phase) == 2,
            "FacebookCore dependency or link is shared with another target")
    pins = json.loads((PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"]
    require(pins == [{"identity": "facebook-ios-sdk", "kind": "remoteSourceControl", "location": URL,
                      "state": {"revision": REVISION, "version": VERSION}}], "Unexpected resolved package")


def check_sources():
    check_project()
    info = read_plist(ROOT / "NekoWidget/Info.plist")
    check_plist(info)
    require(info["FacebookAppID"] == "$(META_APP_ID)" and info["FacebookClientToken"] == "$(META_CLIENT_TOKEN)",
            "Meta settings must be resolved from xcconfig")
    production = (ROOT / "Config.Production.xcconfig").read_text(encoding="utf-8")
    require(re.search(r"(?m)^META_APP_ID = 1832688151264848$", production), "Incorrect public Meta app")
    common = (ROOT / "Config.xcconfig").read_text(encoding="utf-8")
    require(re.search(r"(?m)^META_CLIENT_TOKEN = [0-9a-f]{32}$", common), "Missing client configuration")
    for name in EXTENSIONS:
        keys = read_plist(ROOT / name / "Info.plist")
        require(not any(k.startswith(("Facebook", "FBSDK", "SKAdNetwork", "NSUserTracking")) for k in keys), name)
    for folder in ("NekoWidget", "Shared", *EXTENSIONS):
        for path in (ROOT / folder).rglob("*"):
            if path.suffix not in (".swift", ".m", ".mm", ".h"):
                continue
            source = path.read_text(encoding="utf-8")
            require(not re.search(r"\b(AppTrackingTransparency|ATTrackingManager|ASIdentifierManager|"
                                  r"requestTrackingAuthorization|advertisingIdentifier|FBSDKAppEvents|AppEvents)\b",
                                  source), f"Tracking or manual event API in {path.name}")
            if path != DELEGATE:
                require(not re.search(r"\b(FacebookCore|FBSDKCoreKit|FBAEMKit|FacebookLogin|FacebookShare)\b",
                                      source), f"Unexpected SDK access in {path.name}")
    source = DELEGATE.read_text(encoding="utf-8")
    startup = source.split("ApplicationDelegate.shared.application(application, didFinishLaunchingWithOptions: nil)")
    require(len(startup) == 2, "Only the data-free SDK launch call is allowed")
    for feature in ("AAM", "codelessEvents", "suggestedEvents", "instrument", "appEventsCloudbridge"):
        require(f"features.disableFeature(.{feature})" in startup[0], "Missing local protection: " + feature)
    for assignment in ("Settings.shared.isAdvertiserTrackingEnabled = false", "Settings.shared.isEventDataUsageLimited = true"):
        require(assignment in startup[0], assignment)


def check_synthetic_app(app):
    info = read_plist(app / "Info.plist")
    check_plist(info)
    require(info.get("CFBundleSupportedPlatforms") == ["iPhoneSimulator"], "Expected a Simulator app")
    require(info["FacebookAppID"] == "1" and info["FacebookClientToken"] == "synthetic-client-token",
            "The launch probe requires synthetic credentials")
    domains = info["NSAppTransportSecurity"]["NSPinnedDomains"]
    for name in ("facebook.com", "facebook.net", "fbcdn.net", "fb.gg"):
        require(domains[name] == {"NSIncludesSubdomains": True, "NSPinnedCAIdentities": [
            {"SPKI-SHA256-BASE64": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}]}, "Missing synthetic TLS block")
    manifest = app / "Frameworks/FBSDKCoreKit.framework/PrivacyInfo.xcprivacy"
    require(hashlib.sha256(plistlib.dumps(read_plist(manifest))).hexdigest() == CORE_MANIFEST,
            "Packaged privacy manifest differs from the pinned CoreKit release")
    extensions = list(app.rglob("*.appex"))
    require({"NekoWidgetWidgetExtension.appex", "NekoWidgetShareExtension.appex"} <= {p.name for p in extensions},
            "Expected both shipping extensions")
    for product in extensions:
        info = read_plist(product / "Info.plist")
        linked = subprocess.check_output(["otool", "-L", product / info["CFBundleExecutable"]], text=True)
        require(not re.search(r"(?:FBSDK|FBAEM|Facebook)\w*\.framework/", linked), "Meta linked in " + product.name)
        require(not any(p.name.startswith(("FBSDK", "FBAEM", "Facebook")) for p in product.rglob("*")),
                "Meta embedded in " + product.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--synthetic-app", type=Path)
    args = parser.parse_args()
    if args.synthetic_app:
        check_synthetic_app(args.synthetic_app)
    else:
        check_sources()
    print("Meta SDK checks passed")
