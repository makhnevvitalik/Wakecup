#!/usr/bin/env python3
"""Create the signed release descriptor consumed by Wakecup."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import subprocess

from release_metadata import read_metadata


def asset(path):
    digest = hashlib.sha256()
    length = 0
    with path.open("rb") as stream:
        while chunk := stream.read(64 * 1024):
            length += len(chunk)
            digest.update(chunk)
    if not 0 < length <= 100_000_000:
        raise ValueError(f"Unsupported update archive size: {path.name}")
    return {"bytes": length, "sha256": digest.hexdigest()}


def signed_manifest(directory, metadata, key):
    stem = f"Wakecup-{metadata['version']}-universal"
    payload = {
        "format": 1,
        "version": metadata["version"],
        "build": int(metadata["build"]),
        "zip": asset(directory / f"{stem}.zip"),
        "dmg": asset(directory / f"{stem}.dmg"),
    }
    manifest = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode()
    signature = subprocess.run(
        ["/usr/bin/openssl", "dgst", "-sha256", "-sign", str(key)],
        input=manifest, stdout=subprocess.PIPE, check=True,
    ).stdout
    return {"manifest": base64.b64encode(manifest).decode(), "signature": base64.b64encode(signature).decode()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("key", type=Path)
    args = parser.parse_args()
    metadata = read_metadata(args.directory / "Wakecup.app/Contents/Info.plist")
    envelope = signed_manifest(args.directory, metadata, args.key)
    (args.directory / "Wakecup-update.json").write_text(json.dumps(envelope) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
