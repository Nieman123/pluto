import os
import tempfile
import unittest
import zipfile

import report_bundle_size as report


class ReportBundleSizeTest(unittest.TestCase):
    def test_counts_arm64_and_skips_other_abis_and_metadata(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "app.aab")
            with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as bundle:
                bundle.writestr("base/lib/arm64-v8a/libapp.so", b"a" * 100)
                bundle.writestr("base/lib/armeabi-v7a/libapp.so", b"b" * 500)
                bundle.writestr("base/assets/flutter_assets/assets/big.webp", b"c" * 40)
                bundle.writestr("BUNDLE-METADATA/x", b"d" * 900)
            groups, assets = report.summarize(path)
            self.assertEqual(groups, {"Dart app code (libapp.so)": 100, "Images and other Flutter assets": 40})
            self.assertEqual(assets, [(40, "assets/big.webp")])
            self.assertIn("Total: 0.00 MB", report.render(path))


if __name__ == "__main__":
    unittest.main()
