import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tools"))
from sign_update_manifest import signed_manifest


class SignedReleaseTests(unittest.TestCase):
    def test_both_archives_are_bound_to_the_signed_version(self):
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            key = directory / "key.pem"
            public_key = directory / "public.pem"
            subprocess.run(["/usr/bin/openssl", "genrsa", "-out", str(key), "2048"],
                           check=True, capture_output=True)
            subprocess.run(["/usr/bin/openssl", "pkey", "-in", str(key), "-pubout", "-out", str(public_key)],
                           check=True, capture_output=True)
            for suffix in ("zip", "dmg"):
                (directory / f"Wakecup-1.2.0-universal.{suffix}").write_bytes(suffix.encode())
            result = signed_manifest(directory, {"version": "1.2.0", "build": "18"}, key)
            signature = directory / "signature"
            signature.write_bytes(base64.b64decode(result["signature"]))
            manifest = base64.b64decode(result["manifest"])
            command = ["/usr/bin/openssl", "dgst", "-sha256", "-verify", str(public_key), "-signature", str(signature)]
            subprocess.run(command, input=manifest, check=True, capture_output=True)
            self.assertNotEqual(subprocess.run(command, input=manifest + b" ", capture_output=True).returncode, 0)
            contents = json.loads(manifest)
            self.assertEqual(contents["build"], 18)
            self.assertEqual(contents["version"], "1.2.0")
            for kind in ("zip", "dmg"):
                self.assertEqual(contents[kind], {"bytes": 3, "sha256": hashlib.sha256(kind.encode()).hexdigest()})
