import base64
import json
import os
import pathlib
import plistlib
import re
import struct
import subprocess
import unittest
import xml.etree.ElementTree as ET


ROOT = pathlib.Path(__file__).resolve().parents[2]


class FlutterIosIntegrationTest(unittest.TestCase):
    def test_document_associations_and_ios_private_storage_policy(self):
        for platform in ("ios", "macos"):
            with self.subTest(platform=platform):
                info = plistlib.loads((ROOT / platform / "Runner/Info.plist").read_bytes())
                documents = info["CFBundleDocumentTypes"]
                self.assertEqual(
                    {uti for item in documents for uti in item["LSItemContentTypes"]},
                    {"org.idpf.epub-container", "com.adobe.pdf", "dev.shosai.cbz",
                     "dev.shosai.cbr", "dev.shosai.fb2", "public.plain-text",
                     "dev.shosai.markdown"},
                )
                # Comic archives have no system type, so both apps declare one
                # for the .cbz extension and its MIME types.
                cbz = next(item for item in info["UTImportedTypeDeclarations"]
                           if item["UTTypeIdentifier"] == "dev.shosai.cbz")
                self.assertEqual(cbz["UTTypeConformsTo"], ["public.zip-archive"])
                self.assertEqual(cbz["UTTypeTagSpecification"], {
                    "public.filename-extension": ["cbz"],
                    "public.mime-type": [
                        "application/vnd.comicbook+zip",
                        "application/x-cbz",
                    ],
                })
                cbr = next(item for item in info["UTImportedTypeDeclarations"]
                           if item["UTTypeIdentifier"] == "dev.shosai.cbr")
                self.assertEqual(cbr["UTTypeConformsTo"], ["public.data"])
                self.assertEqual(cbr["UTTypeTagSpecification"], {
                    "public.filename-extension": ["cbr"],
                    "public.mime-type": [
                        "application/vnd.comicbook-rar", "application/x-cbr",
                    ],
                })
                markdown = next(item for item in info["UTImportedTypeDeclarations"]
                                if item["UTTypeIdentifier"] == "dev.shosai.markdown")
                self.assertEqual(markdown["UTTypeConformsTo"], ["public.plain-text"])
                self.assertEqual(markdown["UTTypeTagSpecification"], {
                    "public.filename-extension": ["md", "markdown"],
                    "public.mime-type": "text/markdown",
                })
                for item in documents:
                    self.assertEqual(item["CFBundleTypeRole"], "Viewer")
                    self.assertEqual(item["LSHandlerRank"], "Alternate")
                if platform == "ios":
                    self.assertFalse(info["UIFileSharingEnabled"])
                    self.assertFalse(info["LSSupportsOpeningDocumentsInPlace"])
                else:
                    epub = next(item for item in info["UTImportedTypeDeclarations"]
                                if item["UTTypeIdentifier"] == "org.idpf.epub-container")
                    self.assertEqual(epub["UTTypeTagSpecification"], {
                        "public.filename-extension": ["epub"],
                        "public.mime-type": "application/epub+zip",
                    })

    def test_apple_editions_select_complete_icon_catalogs(self):
        production = (ROOT / "darwin/Production.xcconfig").read_text()
        self.assertRegex(production, r"(?m)^SHOSAI_APP_ICON = AppIcon$")
        for platform in ("ios", "macos"):
            with self.subTest(platform=platform):
                project = (ROOT / platform / "Runner.xcodeproj/project.pbxproj").read_text()
                icons = []
                for mode, settings in re.findall(
                    r'/\* (Debug|Profile|Release) \*/ = \{(.*?)\n\t\t\};', project, re.S
                ):
                    icon = re.search(r'ASSETCATALOG_COMPILER_APPICON_NAME = ([^;]+);', settings)
                    if icon:
                        icons.append((mode, icon[1]))
                self.assertCountEqual(icons, [
                    (mode, '"$(SHOSAI_APP_ICON)"')
                    for mode in ("Debug", "Profile", "Release")
                ])
                configs = (
                    ("Flutter/Debug.xcconfig", "Flutter/Release.xcconfig")
                    if platform == "ios" else ("Runner/Configs/AppInfo.xcconfig",)
                )
                for config in configs:
                    self.assertRegex(
                        (ROOT / platform / config).read_text(),
                        r"(?m)^SHOSAI_APP_ICON = AppIconDev$",
                    )
                for name in ("AppIcon", "AppIconDev"):
                    catalog = ROOT / platform / f"Runner/Assets.xcassets/{name}.appiconset"
                    for image in json.loads((catalog / "Contents.json").read_text())["images"]:
                        png = (catalog / image["filename"]).read_bytes()
                        size = round(float(image["size"].split("x")[0]) * float(image["scale"][:-1]))
                        self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
                        self.assertEqual(struct.unpack(">II", png[16:24]), (size, size))
        self.assertEqual(
            (ROOT / "ios/Runner/Assets.xcassets/AppIconDev.appiconset/Icon-App-1024x1024@1x.png").read_bytes(),
            (ROOT / "assets/shosai-dev-icon.png").read_bytes(),
        )

    def test_apple_build_rejects_mixed_app_editions(self):
        for bundle_id, defines, valid in (
            ("dev.shosai.reader", ["SHOSAI_PRODUCTION=true", "OTHER=example"], True),
            ("dev.shosai.shosai", [], True),
            ("dev.shosai.shosai-flutter", ["SHOSAI_PRODUCTION=true"], False),
            ("dev.shosai.reader", ["SHOSAI_PRODUCTION=false"], False),
            ("dev.shosai.reader", ["SHOSAI_PRODUCTION=true", "SHOSAI_PRODUCTION=false"], False),
        ):
            with self.subTest(bundle_id=bundle_id, defines=defines):
                result = subprocess.run(
                    ["/bin/sh", ROOT / "darwin/check-app-identity.sh"],
                    env={**os.environ, "PRODUCT_BUNDLE_IDENTIFIER": bundle_id,
                         "DART_DEFINES": ",".join(base64.b64encode(item.encode()).decode()
                                                 for item in defines)},
                    capture_output=True,
                )
                self.assertEqual(result.returncode == 0, valid, result.stderr)

    def test_initial_ios_controller_enables_native_state_restoration(self):
        storyboard = ET.parse(
            ROOT / "ios/Runner/Base.lproj/Main.storyboard"
        ).getroot()
        initial_controller_id = storyboard.attrib["initialViewController"]
        initial_controller = storyboard.find(
            f".//viewController[@id='{initial_controller_id}']"
        )

        self.assertIsNotNone(initial_controller)
        self.assertEqual(
            initial_controller.attrib.get("customClass"), "FlutterViewController"
        )
        self.assertEqual(
            initial_controller.attrib.get("restorationIdentifier"), "shosai-reader"
        )


if __name__ == "__main__":
    unittest.main()
