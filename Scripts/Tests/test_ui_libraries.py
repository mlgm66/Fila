import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class UILibraryChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.check = root / "Scripts/check-ui-libraries.sh"
        self.check.parent.mkdir()
        shutil.copyfile(Path(__file__).resolve().parents[1] / self.check.name, self.check)
        (root / "Configuration").mkdir()
        (root / "Configuration/Base.xcconfig").write_text("IPHONEOS_DEPLOYMENT_TARGET = 15.0\n")
        for name in ("Frameworks", "Filad", "FilaArchive"):
            (root / name).mkdir()
        for name in ("FilaBackendUI", "FilaApplications", "FilaMusicLibrary", "FilaSMB", "FilaWebDAV",
                     "FilaTerminal", "FilaProtocol", "FilaFileOps", "FilaLog"):
            (root / "Packages/FilaKit/Sources" / name).mkdir(parents=True)
        ui = root / "Fila/Interface"
        self.sheet = ui / "Shared/UIViewController+Sheet.swift"
        self.preview = ui / "Browser/FolderDecorationPreviewViewController.swift"
        self.tabs = ui / "Tabs/TabSwitcherViewController.swift"
        for path in (self.sheet, self.preview, self.tabs):
            path.parent.mkdir(parents=True)
        self.sheet.write_text("viewController.modalPresentationStyle = .formSheet\n"
                              "viewController.preferredContentSize = FilaUI.formSheetSize\n")
        self.preview.write_text("preferredContentSize = CGSize(width: 320, height: size.height + 2 * FilaUI.Spacing.large)\n")
        self.tabs.write_text("card.frame = contentView.bounds\n")

    def run_check(self):
        return subprocess.run(["bash", self.check], capture_output=True, text=True)

    def test_sheet_preview_and_transition_are_allowed(self):
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_tab_cards_cannot_reintroduce_autoresizing_masks(self):
        self.tabs.write_text("card.autoresizingMask = []\ncard.autoresizingMask = [.flexibleWidth, .flexibleHeight]\n")
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("card.autoresizingMask = []", result.stderr)
        self.assertIn("card.autoresizingMask = [.flexibleWidth, .flexibleHeight]", result.stderr)

    def test_another_size_in_the_preview_file_is_rejected(self):
        self.preview.write_text(self.preview.read_text() + "other.preferredContentSize = FilaUI.formSheetSize\n")
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("other.preferredContentSize", result.stderr)

    def test_other_controllers_cannot_set_sheet_style_or_card_mask(self):
        self.preview.write_text(self.preview.read_text() + "viewController.modalPresentationStyle = .formSheet\n"
                                "card.autoresizingMask = []\n")
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("viewController.modalPresentationStyle", result.stderr)
        self.assertIn("card.autoresizingMask", result.stderr)

    def test_sheet_file_cannot_assign_another_size(self):
        self.sheet.write_text(self.sheet.read_text() + "viewController.preferredContentSize = customSize\n")
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("customSize", result.stderr)
