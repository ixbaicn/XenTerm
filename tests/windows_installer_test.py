#!/usr/bin/env python3
"""Static contract checks for the XenTerm Windows MSI installer.

These checks run everywhere (Linux CI included): they parse the WiX sources and
the packaging script and assert the installer contract that the real MSI
lifecycle test (tests/windows_installer_e2e.ps1, Windows only) then exercises.
The point is to fail a change that reintroduces hardcoded absolute paths or
drops the upgrade/repair/uninstall guarantees, without needing a Windows agent.

Run: python3 tests/windows_installer_test.py
"""

import pathlib
import re
import unittest
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[1]
WIX = ROOT / "packaging" / "windows" / "main.wxs"
ACTIONS = ROOT / "packaging" / "windows" / "installer_actions.c"
PACKAGER = ROOT / "apps" / "xenterm" / "tool" / "package_windows_installer.ps1"
CI = ROOT / ".github" / "workflows" / "ci.yml"
RELEASE = ROOT / ".github" / "workflows" / "release.yml"

W = "{http://schemas.microsoft.com/wix/2006/wi}"
U = "{http://schemas.microsoft.com/wix/UtilExtension}"

FEATURE_IDS = {
    "MainProgram",
    "CommandLineIntegration",
    "StartMenuIntegration",
    "DesktopIntegration",
}
OPTIONAL_FEATURES = {
    "CommandLineIntegration": "CommandLinePath",
    "StartMenuIntegration": "StartMenuShortcut",
    "DesktopIntegration": "DesktopShortcut",
}
# Any absolute drive path, %PROGRAMFILES% expansion or user-profile expansion in
# an installer attribute is a hazard: the MSI must use the Windows Installer
# system folder properties instead.
ABSOLUTE_PATH = re.compile(r"[A-Za-z]:\\|%(?:ProgramFiles(?:\(x86\))?|SystemRoot|WINDIR|"
                           r"ProgramData|LOCALAPPDATA|APPDATA|USERPROFILE)%", re.IGNORECASE)


def children(element, tag):
    return element.findall(tag)


def feature_map(root):
    mapping = {}
    for feature in root.findall(f".//{W}Feature"):
        for ref in children(feature, f"{W}ComponentRef"):
            mapping.setdefault(ref.get("Id"), []).append(feature.get("Id"))
    return mapping


def custom_actions(root):
    return {
        action.get("Id"): action
        for action in root.findall(f".//{W}CustomAction")
    }


class WindowsInstallerContract(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tree = ET.parse(WIX)
        cls.root = cls.tree.getroot()
        cls.actions_source = ACTIONS.read_text(encoding="utf-8")
        cls.packager_source = PACKAGER.read_text(encoding="utf-8")
        cls.ci_source = CI.read_text(encoding="utf-8")
        cls.release_source = RELEASE.read_text(encoding="utf-8")

    # -- product scope and upgrade identity --------------------------------

    def test_per_machine_elevated_product_identity(self):
        product = self.root.find(f"{W}Product")
        self.assertIsNotNone(product)
        self.assertEqual(product.get("Id"), "*")
        self.assertEqual(product.get("UpgradeCode"), "6E8F2A1B-3C4D-4E5F-9A0B-1C2D3E4F5A6B")
        package = product.find(f"{W}Package")
        self.assertEqual(package.get("InstallScope"), "perMachine")
        self.assertEqual(package.get("InstallPrivileges"), "elevated")
        self.assertGreaterEqual(int(package.get("InstallerVersion")), 500)

    def test_major_upgrade_migrates_choices(self):
        upgrade = self.root.find(f".//{W}MajorUpgrade")
        self.assertIsNotNone(upgrade)
        self.assertEqual(upgrade.get("Schedule"), "afterInstallInitialize")
        self.assertEqual(upgrade.get("MigrateFeatures"), "yes")
        self.assertEqual(upgrade.get("AllowSameVersionUpgrades"), "yes")
        self.assertTrue(upgrade.get("DowngradeErrorMessage"))

    # -- no hardcoded paths, system folder properties only ------------------

    def test_no_hardcoded_absolute_paths(self):
        for element in self.root.iter():
            for attribute, value in element.attrib.items():
                message = f"hardcoded path in {element.tag} {attribute}={value!r}"
                self.assertIsNone(ABSOLUTE_PATH.search(value), message)
            if element.text:
                self.assertIsNone(ABSOLUTE_PATH.search(element.text),
                                  f"hardcoded path in {element.tag} text {element.text!r}")

    def test_install_directory_defaults_to_system_declared_program_files(self):
        install = self.root.find(f".//{W}Directory[@Id='INSTALLFOLDER']")
        self.assertIsNotNone(install)
        self.assertEqual(install.get("Name"), "XenTerm")
        parent = self.root.find(f".//{W}Directory[@Id='ProgramFiles64Folder']")
        self.assertIsNotNone(parent)
        self.assertIn(install, parent.findall(f"{W}Directory"))

    def test_shortcuts_use_shell_known_folders(self):
        shortcuts = {s.get("Id"): s for s in self.root.findall(f".//{W}Shortcut")}
        self.assertEqual(set(shortcuts), {"XenTermStartMenuShortcut", "XenTermDesktopShortcut"})
        for shortcut in shortcuts.values():
            self.assertEqual(shortcut.get("Target"), "[INSTALLFOLDER]xenterm.exe")
            self.assertEqual(shortcut.get("WorkingDirectory"), "INSTALLFOLDER")
        self.assertIsNotNone(self.root.find(f".//{W}Directory[@Id='ProgramMenuFolder']"))
        self.assertIsNotNone(self.root.find(f".//{W}Directory[@Id='DesktopFolder']"))

    def test_path_entry_uses_machine_environment_append_semantics(self):
        component = self.root.find(f".//{W}Component[@Id='CommandLinePath']")
        self.assertIsNotNone(component)
        self.assertEqual(component.get("Win64"), "yes")
        environment = component.find(f"{W}Environment")
        self.assertIsNotNone(environment)
        self.assertEqual(environment.get("Name"), "PATH")
        self.assertEqual(environment.get("Value"), "[INSTALLFOLDER]")
        self.assertEqual(environment.get("Action"), "set")
        self.assertEqual(environment.get("Part"), "last")
        self.assertEqual(environment.get("System"), "yes")
        self.assertEqual(environment.get("Permanent"), "no")

    # -- optional feature tree ---------------------------------------------

    def test_feature_ids_are_stable_and_optional_integrations_default_on(self):
        features = {f.get("Id"): f for f in self.root.findall(f".//{W}Feature")}
        self.assertEqual(set(features), FEATURE_IDS)
        main = features["MainProgram"]
        self.assertEqual(main.get("Level"), "1")
        self.assertEqual(main.get("Absent"), "disallow")
        self.assertEqual(main.get("AllowAdvertise"), "no")
        self.assertEqual(main.get("ConfigurableDirectory"), "INSTALLFOLDER")
        for feature_id in ("CommandLineIntegration", "StartMenuIntegration", "DesktopIntegration"):
            feature = features[feature_id]
            self.assertEqual(feature.get("Level"), "1", f"{feature_id} must default to selected")
            self.assertEqual(feature.get("AllowAdvertise"), "no")
            self.assertIsNotNone(feature.find(f"{W}ComponentRef"), f"{feature_id} has no component")
            self.assertIn(feature, main.findall(f"{W}Feature"), f"{feature_id} must be a child of MainProgram")

    def test_integration_components_belong_to_exactly_one_optional_feature(self):
        owners = feature_map(self.root)
        for feature_id, component_id in OPTIONAL_FEATURES.items():
            self.assertEqual(owners.get(component_id), [feature_id],
                             f"{component_id} must be owned only by {feature_id}")
        self.assertEqual(owners.get("InstallStateRegistry"), ["MainProgram"])

    # -- remembered install directory (registry, upgrade/repair/Change) -----

    def test_install_directory_is_recorded_in_the_registry(self):
        component = self.root.find(f".//{W}Component[@Id='InstallStateRegistry']")
        self.assertIsNotNone(component)
        self.assertEqual(component.get("Win64"), "yes")
        values = {v.get("Name"): v for v in component.findall(f"{W}RegistryValue")}
        location = values.get("InstallLocation")
        self.assertIsNotNone(location)
        self.assertEqual(location.get("Root"), "HKLM")
        self.assertEqual(location.get("Key"), "SOFTWARE\\XenTerm")
        self.assertEqual(location.get("Value"), "[INSTALLFOLDER]")
        self.assertEqual(location.get("KeyPath"), "yes")
        self.assertEqual(values["Version"].get("Value"), "$(var.AppVersion)")

    def test_previous_install_directory_is_searched_declaratively(self):
        prop = self.root.find(f".//{W}Property[@Id='PREVIOUSINSTALLFOLDER']")
        self.assertIsNotNone(prop)
        self.assertEqual(prop.get("Secure"), "yes")
        search = prop.find(f"{W}RegistrySearch")
        self.assertIsNotNone(search)
        self.assertEqual(search.get("Root"), "HKLM")
        self.assertEqual(search.get("Key"), "SOFTWARE\\XenTerm")
        self.assertEqual(search.get("Name"), "InstallLocation")
        self.assertEqual(search.get("Type"), "raw")
        self.assertEqual(search.get("Win64"), "yes")
        self.assertEqual(self.root.find(f".//{W}Property[@Id='INSTALLFOLDER']").get("Secure"), "yes")

    def test_restore_and_path_ownership_actions_are_wired(self):
        actions = custom_actions(self.root)
        restore = actions["RestoreInstallLocationAction"]
        self.assertEqual(restore.get("DllEntry"), "RestoreInstallLocation")
        self.assertEqual(restore.get("BinaryKey"), "XenTermInstallerActions")
        self.assertEqual(restore.get("Execute"), "immediate")
        self.assertEqual(restore.get("Return"), "check")
        preserve = actions["PreserveForeignPathAction"]
        self.assertEqual(preserve.get("DllEntry"), "PreserveForeignPath")
        self.assertEqual(preserve.get("Execute"), "immediate")
        self.assertEqual(preserve.get("Return"), "check")

        for sequence, action_id in (
            (self.root.find(f".//{W}InstallUISequence"), "RestoreInstallLocationAction"),
            (self.root.find(f".//{W}InstallExecuteSequence"), "RestoreInstallLocationAction"),
        ):
            self.assertIsNotNone(sequence)
            scheduled = {c.get("Action"): c for c in sequence.findall(f"{W}Custom")}
            self.assertIn(action_id, scheduled)
            self.assertEqual(scheduled[action_id].get("After"), "AppSearch")
            self.assertIn("NOT INSTALLFOLDER", scheduled[action_id].text)

        execute = self.root.find(f".//{W}InstallExecuteSequence")
        scheduled = {c.get("Action"): c for c in execute.findall(f"{W}Custom")}
        self.assertEqual(scheduled["PreserveForeignPathAction"].get("Before"), "InstallValidate")

    def test_custom_action_source_matches_the_wix_contract(self):
        for symbol in (
            "RestoreInstallLocation",
            "PreserveForeignPath",
            "INSTALLFOLDER",
            "PREVIOUSINSTALLFOLDER",
            "WIX_UPGRADE_DETECTED",
            "CommandLinePath",
            "SYSTEM\\\\CurrentControlSet\\\\Control\\\\Session Manager\\\\Environment",
            "MsiSetComponentStateW",
        ):
            self.assertIn(symbol, self.actions_source, f"installer_actions.c lost {symbol}")
        # Ownership must be decided against the raw registry PATH, never by
        # expanding (and thereby rewriting) the user's environment block.
        self.assertIn("RegQueryValueExW", self.actions_source)

    # -- update / repair / uninstall services ------------------------------

    def test_add_remove_programs_offers_change_and_repair(self):
        properties = {p.get("Id"): p for p in self.root.findall(f".//{W}Property")}
        for hidden in ("ARPNOMODIFY", "ARPNOREPAIR", "ARPSYSTEMCOMPONENT"):
            self.assertNotIn(hidden, properties, f"{hidden} would hide maintenance actions")
        self.assertEqual(properties["ARPPRODUCTICON"].get("Value"), "ProductICO")
        self.assertEqual(properties["ARPINSTALLLOCATION"].get("Secure"), "yes")
        self.assertTrue(properties["ARPHELPLINK"].get("Value"))
        self.assertIn("github.com/ixbaicn/XenTerm", properties["ARPURLINFOABOUT"].get("Value", ""))
        self.assertIn("/releases", properties["ARPURLUPDATEINFO"].get("Value", ""))
        self.assertTrue(properties["ARPCOMMENTS"].get("Value"))
        self.assertEqual(properties["ARPCOMMENTS"].get("Value"), "$(var.AppVersion)")

        actions = custom_actions(self.root)
        self.assertEqual(actions["SetARPInstallLocation"].get("Property"), "ARPINSTALLLOCATION")
        self.assertEqual(actions["SetARPInstallLocation"].get("Value"), "[INSTALLFOLDER]")
        execute = self.root.find(f".//{W}InstallExecuteSequence")
        scheduled = {c.get("Action"): c for c in execute.findall(f"{W}Custom")}
        self.assertEqual(scheduled["SetARPInstallLocation"].get("After"), "CostFinalize")
        self.assertEqual(scheduled["SetARPInstallLocation"].text, "NOT REMOVE")

    def test_repair_and_upgrade_can_close_a_running_application(self):
        close = self.root.find(f".//{U}CloseApplication")
        self.assertIsNotNone(close)
        self.assertEqual(close.get("Target"), "xenterm.exe")
        self.assertEqual(close.get("PromptToContinue"), "yes")
        self.assertEqual(close.get("TerminateProcess"), "0")
        self.assertEqual(close.get("RebootPrompt"), "no")
        self.assertIn("WIX_UPGRADE_DETECTED", close.text)
        self.assertIn("Installed", close.text)

    def test_uninstall_only_touches_installer_owned_entries(self):
        # No wildcard/recurse removal: user data and unrelated files survive.
        self.assertEqual(self.root.findall(f".//{W}RemoveFile"), [])
        self.assertEqual(self.root.findall(f".//{U}RemoveFolderEx"), [])
        folders = self.root.findall(f".//{W}RemoveFolder")
        self.assertEqual(len(folders), 1)
        self.assertEqual(folders[0].get("On"), "uninstall")
        menu = self.root.find(f".//{W}Directory[@Id='XenTermMenuFolder']")
        self.assertIsNotNone(menu)
        self.assertIn(folders[0], menu.iter())
        self.assertIsNone(self.root.find(f".//{W}Directory[@Id='INSTALLFOLDER']/{W}RemoveFolder"))

        # Only the installer-written PATH value is removed on uninstall.
        environment = self.root.find(f".//{W}Component[@Id='CommandLinePath']/{W}Environment")
        self.assertEqual(environment.get("Permanent"), "no")

    # -- user interface ----------------------------------------------------

    def test_feature_tree_ui_exposes_the_integrations(self):
        refs = {r.get("Id") for r in self.root.findall(f".//{W}UIRef")}
        self.assertIn("WixUI_FeatureTree", refs)
        self.assertIn("WixUI_ErrorProgressText", refs)
        variable = self.root.find(f".//{W}WixVariable[@Id='WixUILicenseRtf']")
        self.assertIsNotNone(variable)
        self.assertEqual(variable.get("Value"), "$(var.LicenseRtf)")
        # WixUI_FeatureTree has no install-directory page; a WIXUI_INSTALLDIR
        # property would be dead configuration and mislead maintainers.
        self.assertIsNone(self.root.find(f".//{W}Property[@Id='WIXUI_INSTALLDIR']"))

    # -- packaging pipeline ------------------------------------------------

    def test_packaging_script_builds_native_actions_and_passes_defines(self):
        source = self.packager_source
        for needle in (
            "installer_actions.c",
            "Build-InstallerActions",
            "cl.exe",
            "/LD", "/WX", "/MT",
            "msi.lib",
            "advapi32.lib",
            "-dInstallerActionsDll",
            "vswhere",
            "Find-VcVars64",
        ):
            self.assertIn(needle, source, f"packaging script lost {needle!r}")
        wix = WIX.read_text(encoding="utf-8")
        self.assertIn("$(var.InstallerActionsDll)", wix)

    def test_ci_runs_contract_and_lifecycle_tests(self):
        for needle in ("windows_installer_test.py", "windows_installer_e2e.ps1"):
            self.assertIn(needle, self.ci_source, f"ci.yml does not run {needle}")
        self.assertIn("package_windows_installer.ps1", self.release_source)
        self.assertIn("WixBin", self.release_source)


if __name__ == "__main__":
    unittest.main(verbosity=2)
