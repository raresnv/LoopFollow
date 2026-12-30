#!/usr/bin/env python3
"""Reject an IPA unless its signed main app is provisioned for Critical Alerts."""
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

ipa, identifier = sys.argv[1:]
key = "com.apple.developer.usernotifications.critical-alerts"
with tempfile.TemporaryDirectory() as temporary:
    root = Path(temporary)
    with zipfile.ZipFile(ipa) as archive:
        archive.extractall(root)
    apps = list((root / "Payload").glob("*.app"))
    assert len(apps) == 1, "Expected one main app"
    app = apps[0]
    info = plistlib.loads((app / "Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == identifier, "Unexpected app identifier"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    signature = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(app)])
    entitlements = plistlib.loads(signature[signature.index(b"<?xml"):])
    profile = plistlib.loads(subprocess.check_output([
        "security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")
    ]))
    assert info.get("NSSupportsLiveActivitiesFrequentUpdates") is True
    assert entitlements.get("aps-environment") == "production", "Expected production APNs signature"
    assert profile["Entitlements"].get("aps-environment") == "production", "Expected production APNs profile"
    print("Verified production APNs and frequent Live Activity updates")
    assert entitlements.get(key) is True, "Critical Alerts absent from signature"
    assert profile["Entitlements"].get(key) is True, "Critical Alerts absent from profile"
    assert profile["Entitlements"]["application-identifier"] == entitlements["application-identifier"]
    assert entitlements["application-identifier"].endswith("." + identifier)
    print(f"Verified {identifier} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}): signed Critical Alerts enabled")

    group_key = "com.apple.security.application-groups"
    group = "group." + identifier
    assert group in entitlements.get(group_key, []), "Missing main app group"
    extension = app / "PlugIns" / "LoopFollowNotificationService.appex"
    extension_info = plistlib.loads((extension / "Info.plist").read_bytes())
    extension_id = identifier + ".LoopFollowNotificationService"
    assert extension_info["CFBundleIdentifier"] == extension_id
    signature = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", str(extension)])
    signed = plistlib.loads(signature[signature.index(b"<?xml"):])
    provisioned = plistlib.loads(subprocess.check_output([
        "security", "cms", "-D", "-i", str(extension / "embedded.mobileprovision")
    ]))["Entitlements"]
    assert signed["application-identifier"] == entitlements["application-identifier"] + ".LoopFollowNotificationService"
    assert provisioned["application-identifier"] == signed["application-identifier"]
    assert group in signed.get(group_key, []), "Missing signed notification service group"
    assert group in provisioned.get(group_key, []), "Missing provisioned notification service group"
    print("Verified notification service signature and shared LoopFollow App Group")
