"""The app name, executable and bundle id must never carry a version (v2, -v3, .v5).
Versions live only in CFBundleShortVersionString / CFBundleVersion."""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NAME_BAD = re.compile(r"(^|[ ._-])[vV][0-9]+$")
ID_BAD = re.compile(r"\.[vV][0-9]+$")


def test_project_yml_names_are_version_free():
    text = (ROOT / "project.yml").read_text()
    for key in ("PRODUCT_NAME", "CFBundleDisplayName", "CFBundleName"):
        for m in re.finditer(rf"^\s*{key}:\s*(.+?)\s*$", text, re.M):
            assert not NAME_BAD.search(m.group(1).strip("\"'")), (key, m.group(1))
    for m in re.finditer(r"^\s*PRODUCT_BUNDLE_IDENTIFIER:\s*(.+?)\s*$", text, re.M):
        assert not ID_BAD.search(m.group(1).strip("\"'")), m.group(1)


def test_info_plist_names_are_version_free():
    text = (ROOT / "SpendTrackerApp" / "Info.plist").read_text()
    for key in ("CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"):
        m = re.search(rf"<key>{key}</key>\s*<string>(.*?)</string>", text)
        if m:
            assert not NAME_BAD.search(m.group(1)), (key, m.group(1))
