#!/usr/bin/env python3
"""Validate the checked-in release identity before building or accessing keys."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess


RELEASE_VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"


def read_metadata(path, tag=None):
    with Path(path).open("rb") as stream:
        return validate_metadata(plistlib.load(stream), tag)


def validate_metadata(info, tag):
    version = info.get("CFBundleShortVersionString", "")
    build = info.get("CFBundleVersion", "")
    if not isinstance(version, str) or not re.fullmatch(RELEASE_VERSION, version):
        raise ValueError("CFBundleShortVersionString must use MAJOR.MINOR.PATCH")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise ValueError("CFBundleVersion must be a positive integer")
    if tag is not None and tag != "v" + version:
        raise ValueError(f"Release tag must be v{version}; got {tag!r}")
    return {"version": version, "build": build}


def version_components(version):
    return tuple(int(component) for component in version.split("."))


def published_build(repo, tag):
    result = subprocess.run(["git", "show", f"refs/tags/{tag}:Info.plist"],
                            cwd=repo, capture_output=True)
    if result.returncode != 0:
        raise ValueError(f"Could not read Info.plist for published release {tag}")
    return int(validate_metadata(plistlib.loads(result.stdout), tag)["build"])


def check_published_build(metadata, published_tags, repo):
    current = version_components(metadata["version"])
    build = int(metadata["build"])
    releases = sorted((version_components(tag[1:]), tag) for tag in published_tags
                      if re.fullmatch("v" + RELEASE_VERSION, tag))
    previous = next((tag for version, tag in reversed(releases) if version < current), None)
    following = next((tag for version, tag in releases if version > current), None)
    if previous:
        previous_build = published_build(repo, previous)
        if build <= previous_build:
            raise ValueError(f"CFBundleVersion {build} must be greater than {previous} (build {previous_build})")
    if following:
        following_build = published_build(repo, following)
        if build >= following_build:
            raise ValueError(f"CFBundleVersion {build} must be less than {following} (build {following_build})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", help="require an exact match with Info.plist")
    parser.add_argument("--published-tags", type=Path, help="file with published stable release tags, one per line")
    args = parser.parse_args()
    try:
        repo = Path(__file__).resolve().parents[1]
        metadata = read_metadata(repo / "Info.plist", args.tag)
        if args.published_tags is not None:
            check_published_build(metadata, args.published_tags.read_text(encoding="utf-8").splitlines(), repo)
        print(json.dumps(metadata))
    except (ValueError, OSError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"Release metadata: {error}\n")


if __name__ == "__main__":
    main()
