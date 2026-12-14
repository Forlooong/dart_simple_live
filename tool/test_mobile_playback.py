"""Cross-check the native declarations that Dart widget tests cannot load."""

from pathlib import Path
import plistlib
import re
import unittest
import xml.etree.ElementTree as ET


APP = Path(__file__).resolve().parents[1] / "simple_live_app"
IOS = APP / "ios/Runner"
ANDROID = APP / "android/app/src/main"
PLAYER = APP / "lib/modules/live_room/player"
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"


class MobilePlaybackTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.plist = plistlib.loads((IOS / "Info.plist").read_bytes())
        cls.manifest = ET.parse(ANDROID / "AndroidManifest.xml").getroot()
        cls.delegate = (IOS / "AppDelegate.swift").read_text(encoding="utf-8")

    def test_pip_uses_the_same_channel_in_both_apps(self):
        dart = (PLAYER / "live_picture_in_picture.dart").read_text(encoding="utf-8")
        channel = re.search(r"MethodChannel\(['\"]([^'\"]+)['\"]\)", dart).group(1)
        swift = (IOS / "LivePictureInPicture.swift").read_text(encoding="utf-8")
        kotlin = (ANDROID / "kotlin/com/xycz/simple_live/MainActivity.kt").read_text(encoding="utf-8")
        for implementation in (swift, kotlin):
            self.assertIn(f'"{channel}"', implementation)
            for method in ("available", "enter", "changed", "close"):
                self.assertIn(f'"{method}"', implementation)
        activity = self.manifest.find(f"application/activity[@{ANDROID_NS}name='.MainActivity']")
        self.assertEqual(activity.attrib[ANDROID_NS + "supportsPictureInPicture"], "true")
        self.assertIn("audio", self.plist["UIBackgroundModes"])
        self.assertIn("LivePictureInPicture(", self.delegate)

    def test_apple_video_bridge_is_compiled_by_runner(self):
        project = (APP / "ios/Runner.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        phases = re.findall(r"isa = PBXSourcesBuildPhase;(.*?)\};", project, re.DOTALL)
        self.assertTrue(any(
            all(f"{name} in Sources" in phase for name in
                ("AppDelegate.swift", "LiveVideoRegistry.m", "LivePictureInPicture.swift"))
            for phase in phases
        ), "The Runner target must include both halves of the PiP bridge")
        bridge = (IOS / "Runner-Bridging-Header.h").read_text(encoding="utf-8")
        self.assertIn('#import "LiveVideoRegistry.h"', bridge)
        self.assertIn("LiveVideoRegistry(registry:", self.delegate)

    def test_apple_task_identifier_matches_the_registered_refresh_job(self):
        dispatcher = APP / "lib/services/live_notifications/android_live_notifications.dart"
        dart = dispatcher.read_text(encoding="utf-8")
        identifier = re.search(r"const appleLiveCheckTask\s*=\s*['\"]([^'\"]+)", dart).group(1)
        self.assertIn(identifier, self.plist["BGTaskSchedulerPermittedIdentifiers"])
        self.assertRegex(self.delegate, r'registerPeriodicTask\(\s*withIdentifier:\s*"' +
                         re.escape(identifier) + '"')
        self.assertIn("fetch", self.plist["UIBackgroundModes"])
        self.assertIn("setPluginRegistrantCallback", self.delegate)
        permissions = {p.attrib[ANDROID_NS + "name"] for p in self.manifest.findall("uses-permission")}
        self.assertIn("android.permission.POST_NOTIFICATIONS", permissions)

    def test_screenshot_permissions_are_configured(self):
        self.assertTrue(self.plist["NSPhotoLibraryAddUsageDescription"].strip())
        podfile = (APP / "ios/Podfile").read_text(encoding="utf-8")
        self.assertRegex(podfile, r"""(?m)^\s*['"]PERMISSION_PHOTOS_ADD_ONLY=1['"]""")
        permissions = {p.attrib[ANDROID_NS + "name"] for p in self.manifest.findall("uses-permission")}
        self.assertIn("android.permission.WRITE_EXTERNAL_STORAGE", permissions)

    def test_phone_builds_share_the_flutter_version(self):
        gradle = (APP / "android/app/build.gradle.kts").read_text(encoding="utf-8")
        self.assertRegex(gradle, r"versionName\s*=\s*flutter\.versionName\b")
        self.assertRegex(gradle, r"versionCode\s*=\s*flutter\.versionCode\b")
        self.assertEqual(self.plist["CFBundleShortVersionString"], "$(FLUTTER_BUILD_NAME)")
        self.assertEqual(self.plist["CFBundleVersion"], "$(FLUTTER_BUILD_NUMBER)")


if __name__ == "__main__":
    unittest.main()
