import importlib.util
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("release_metadata", Path(__file__).resolve().parents[1] / "Tools/release_metadata.py")
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)


class ReleaseMetadataTests(unittest.TestCase):
    def check_metadata(self, version="1.0.0", build="10", tag=None):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Info.plist"
            path.write_bytes(plistlib.dumps({"CFBundleShortVersionString": version, "CFBundleVersion": build}))
            return metadata.read_metadata(path, tag)

    def test_matching_tag(self):
        self.assertEqual(self.check_metadata(tag="v1.0.0"), {"version": "1.0.0", "build": "10"})

    def test_local_build_needs_no_tag(self):
        self.assertEqual(self.check_metadata()["version"], "1.0.0")

    def test_rejects_mismatched_or_malformed_tags(self):
        for tag in ["v1.0.1", "1.0.0", "v1.0.0-beta", "v1.0.0\n", "v1.0.0;echo unsafe"]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                self.check_metadata(tag=tag)

    def test_rejects_invalid_versions(self):
        for version in ["1", "1.0", "1.0.0-beta", "1.0.0\n", 100]:
            with self.subTest(version=version), self.assertRaises(ValueError):
                self.check_metadata(version=version)

    def test_rejects_invalid_builds(self):
        for build in ["0", "-1", "1.2", "10\n", 10]:
            with self.subTest(build=build), self.assertRaises(ValueError):
                self.check_metadata(build=build)


class PublishedBuildTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.repo = Path(scratch.name)
        self.path = self.repo / "Info.plist"
        self.git("init", "-q")
        self.add_tag("v1.9.0", "14")
        self.add_tag("v1.10.0", "16")
        self.add_tag("v1.11.0", "18")

    def git(self, *arguments):
        subprocess.run(["git", "-c", "user.name=Release Test", "-c", "user.email=test@example.invalid",
                        "-c", "commit.gpgsign=false", "-C", self.repo, *arguments],
                       check=True, capture_output=True)

    def add_tag(self, tag, build):
        self.path.write_bytes(plistlib.dumps({"CFBundleShortVersionString": tag[1:], "CFBundleVersion": build}))
        self.git("add", "Info.plist")
        self.git("commit", "-m", tag)
        self.git("tag", "--no-sign", tag)

    def test_rejects_same_or_smaller_build_than_previous_public_release(self):
        for build in ["16", "15"]:
            with self.subTest(build=build), self.assertRaisesRegex(ValueError, r"greater than.*v1\.10\.0.*16"):
                metadata.check_published_build({"version": "1.11.0", "build": build}, ["v1.10.0", "v1.9.0"], self.repo)

    def test_accepts_increased_build_and_repacking_the_same_tag(self):
        metadata.check_published_build({"version": "1.11.0", "build": "17"}, ["v1.9.0", "v1.10.0"], self.repo)
        metadata.check_published_build({"version": "1.10.0", "build": "16"},
                                       ["v1.9.0", "v1.10.0", "v1.11.0", "v1.9.9-beta"], self.repo)

    def test_out_of_order_release_cannot_reuse_a_newer_versions_build(self):
        with self.assertRaisesRegex(ValueError, r"less than.*v1\.11\.0.*18"):
            metadata.check_published_build({"version": "1.10.1", "build": "18"}, ["v1.11.0"], self.repo)

    def test_first_release_and_missing_published_source(self):
        metadata.check_published_build({"version": "1.9.0", "build": "14"}, [], self.repo)
        with self.assertRaisesRegex(ValueError, r"Info\.plist.*v1\.9\.5"):
            metadata.check_published_build({"version": "1.10.0", "build": "16"}, ["v1.9.5"], self.repo)


if __name__ == "__main__":
    unittest.main()
