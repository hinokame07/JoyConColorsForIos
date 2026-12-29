#!/usr/bin/env python3
"""Validate the manually packaged, unsigned iOS device IPA."""

from __future__ import annotations

import argparse
import hashlib
import plistlib
import re
import subprocess
import sys
import zipfile
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn


def fail(message: str) -> NoReturn:
    print(f"IPA validation failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def run(command: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)


def require(condition: bool, message: str) -> None:
    if not condition:
        fail(message)
    print(f"PASS: {message}")


def read_info(path: Path) -> dict[str, Any]:
    try:
        with path.open("rb") as info_file:
            result = plistlib.load(info_file)
    except (OSError, plistlib.InvalidFileException) as error:
        fail(f"cannot read {path}: {error}")
    if not isinstance(result, dict):
        fail(f"{path} is not a property list dictionary")
    return result


def has_signature(path: Path) -> tuple[bool, str]:
    result = run(["codesign", "--display", "--verbose=2", str(path)])
    return result.returncode == 0, result.stdout.strip()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--ipa", required=True, type=Path)
    parser.add_argument("--app-name", required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build-number", required=True)
    parser.add_argument("--sdkroot", required=True)
    args = parser.parse_args()

    app_path = args.app
    ipa_path = args.ipa
    require(app_path.is_dir(), f"compiled app bundle exists: {app_path}")
    require(ipa_path.is_file() and ipa_path.stat().st_size > 0, f"IPA exists and is non-empty: {ipa_path}")
    require(ipa_path.name == "JoyConColorStudio-unsigned.ipa", "IPA filename is JoyConColorStudio-unsigned.ipa")
    require(app_path.name == args.app_name, f"app product name matches discovered target: {args.app_name}")

    info_path = app_path / "Info.plist"
    require(info_path.is_file(), f"app Info.plist exists: {info_path}")
    info = read_info(info_path)

    executable_name = info.get("CFBundleExecutable")
    require(isinstance(executable_name, str) and bool(executable_name), "CFBundleExecutable is present")
    if Path(executable_name).name != executable_name or executable_name in {".", ".."}:
        fail(f"unsafe CFBundleExecutable value: {executable_name!r}")
    executable = app_path / executable_name
    require(executable.is_file(), f"main executable exists: {executable}")

    with zipfile.ZipFile(ipa_path, "r") as archive:
        bad_member = archive.testzip()
        require(bad_member is None, "IPA ZIP entries pass CRC validation")
        entries = archive.namelist()
        app_prefix = f"Payload/{args.app_name}/"
        archived_info_path = app_prefix + "Info.plist"
        require(archived_info_path in entries, f"IPA contains {archived_info_path}")
        try:
            archived_info = plistlib.loads(archive.read(archived_info_path))
        except (KeyError, plistlib.InvalidFileException) as error:
            fail(f"cannot read archived Info.plist: {error}")
        require(archived_info == info, "archived Info.plist matches the compiled app")

        archived_executable_path = app_prefix + executable_name
        require(archived_executable_path in entries, f"IPA contains the main executable: {archived_executable_path}")
        local_digest = hashlib.sha256(executable.read_bytes()).digest()
        archived_digest = hashlib.sha256(archive.read(archived_executable_path)).digest()
        require(local_digest == archived_digest, "archived executable matches the compiled executable")

        archive_provisioning = [
            name for name in entries if PurePosixPath(name).name.lower() == "embedded.mobileprovision"
        ]
        archive_signatures = [
            name
            for name in entries
            if "_codesignature" in {part.lower() for part in PurePosixPath(name).parts}
            or PurePosixPath(name).name.lower() == "coderesources"
        ]

    require(info.get("CFBundleIdentifier") == args.bundle_id, f"bundle identifier matches project: {args.bundle_id}")
    require(
        str(info.get("CFBundleShortVersionString", "")) == args.version,
        f"marketing version matches project: {args.version}",
    )
    require(
        str(info.get("CFBundleVersion", "")) == args.build_number,
        f"build number matches project: {args.build_number}",
    )

    dt_platform = str(info.get("DTPlatformName", "")).lower()
    dt_sdk = str(info.get("DTSDKName", "")).lower()
    sdkroot = args.sdkroot.lower()
    require(dt_platform == "iphoneos", f"Info.plist platform is iPhoneOS: {info.get('DTPlatformName')}")
    require(dt_sdk.startswith("iphoneos"), f"Info.plist SDK is iPhoneOS: {info.get('DTSDKName')}")
    require("iphoneos" in sdkroot and "simulator" not in sdkroot, f"Xcode SDKROOT is iPhoneOS: {args.sdkroot}")

    lipo = run(["xcrun", "lipo", "-archs", str(executable)])
    architectures = lipo.stdout.split()
    require(
        lipo.returncode == 0 and "arm64" in architectures,
        f"main Mach-O contains arm64 architecture (reported: {lipo.stdout.strip() or 'none'})",
    )

    vtool = run(["xcrun", "vtool", "-show-build", str(executable)])
    is_device_platform = bool(re.search(r"\bplatform\s+IOS\b", vtool.stdout, re.IGNORECASE))
    require(vtool.returncode == 0 and is_device_platform, "Mach-O load command identifies the iOS device platform")

    load_commands = run(["xcrun", "otool", "-l", str(executable)])
    require(load_commands.returncode == 0, "main Mach-O load commands can be inspected")
    require("LC_CODE_SIGNATURE" not in load_commands.stdout, "main Mach-O has no embedded code signature")

    local_provisioning = [
        str(path) for path in app_path.rglob("*") if path.name.lower() == "embedded.mobileprovision"
    ]
    require(not archive_provisioning and not local_provisioning, "no embedded.mobileprovision exists in app or IPA")

    local_signatures = [
        str(path)
        for path in app_path.rglob("*")
        if "_codesignature" in {part.lower() for part in path.parts}
        or path.name.lower() == "coderesources"
    ]
    require(not archive_signatures and not local_signatures, "no _CodeSignature or CodeResources exists in app or IPA")

    app_signed, app_codesign_output = has_signature(app_path)
    binary_signed, binary_codesign_output = has_signature(executable)
    if app_signed or binary_signed:
        fail(
            "code signature found in the app or main executable:\n"
            + (app_codesign_output if app_signed else binary_codesign_output)
        )
    require(True, "app bundle and main executable have no code signature")

    print(f"Validated IPA: {ipa_path} ({ipa_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
