"""The store listing check must reject each mistake it was written for."""

import importlib.util
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
REPO = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("metadata", REPO / "scripts/check-store-metadata.py")
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)


class StoreMetadata(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for folder in (metadata.APPLE, metadata.PLAY):
            shutil.copytree(REPO / folder, self.root / folder)

    def errors(self):
        return "\n".join(metadata.check(self.root)[0])

    def append(self, path, text):
        with open(self.root / path, "a", encoding="utf-8") as file:
            file.write(text)

    def test_accepts_the_committed_listing(self):
        self.assertEqual(self.errors(), "")

    def test_rejects_apple_names_in_any_play_text(self):
        for word in ("Apple Speech", "powered by iOS.", "your iPhone"):
            with self.subTest(word=word):
                self.append(metadata.PLAY / "changelogs.txt", f" {word}")
                self.assertIn("Play text names", self.errors())
                (self.root / metadata.PLAY / "changelogs.txt").unlink()
        self.append(metadata.PLAY / "full_description.txt", " apple pie, studios, iOSification")
        self.assertEqual(self.errors(), "")

    def test_rejects_prices_and_discounts(self):
        for text in ("Premium ($3.99/mo)", "\u20ac5 a month", "40% off"):
            with self.subTest(text=text):
                path = self.root / metadata.APPLE_TEXT / "promotional_text.txt"
                path.write_text(text, encoding="utf-8")
                self.assertIn("states a price", self.errors())

    def test_rejects_files_where_fastlane_does_not_look(self):
        shutil.move(self.root / metadata.REVIEW, self.root / metadata.APPLE_TEXT / "review_information")
        self.assertIn("unknown folder", self.errors())
        self.assertIn("missing: Lociate/fastlane/metadata/review_information/notes.txt", self.errors())

    def test_rejects_an_overlong_field(self):
        self.append(metadata.PLAY / "short_description.txt", "x" * 80)
        self.assertIn("too long", self.errors())


if __name__ == "__main__":
    unittest.main()
