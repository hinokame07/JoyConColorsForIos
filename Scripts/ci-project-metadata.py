#!/usr/bin/env python3
"""Discover the generated Xcode container, app scheme, and build metadata."""

from __future__ import annotations

import json
import os
import plistlib
import subprocess
import sys
from pathlib import Path
from typing import Any, NoReturn


ROOT = Path.cwd()


def fail(message: str) -> NoReturn:
    print(f"CI metadata discovery failed: {message}", file=sys.stderr)
    raise SystemExit(1)


def parse_json(output: str) -> Any:
    try:
        return json.loads(output)
    except json.JSONDecodeError:
        decoder = json.JSONDecoder()
        for index, character in enumerate(output):
            if character in "[{":
                try:
                    value, _ = decoder.raw_decode(output[index:])
                    return value
                except json.JSONDecodeError:
                    continue
    fail("xcodebuild did not return valid JSON")


def xcodebuild_json(arguments: list[str]) -> Any:
    result = subprocess.run(
        ["xcodebuild", *arguments],
        cwd=ROOT,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=False,
    )
    if result.returncode != 0:
        fail(f"xcodebuild {' '.join(arguments)} failed:\n{result.stdout}")
    return parse_json(result.stdout)


def setting(target: dict[str, Any], name: str) -> str:
    value = target.get("buildSettings", {}).get(name, "")
    return str(value).strip() if value is not None else ""


def source_info_plist(app_target: dict[str, Any]) -> dict[str, Any]:
    raw_path = setting(app_target, "INFOPLIST_FILE")
    if not raw_path:
        return {}

    source_root = setting(app_target, "SRCROOT") or str(ROOT)
    raw_path = raw_path.replace("$(SRCROOT)", source_root).replace("${SRCROOT}", source_root)
    path = Path(raw_path)
    if not path.is_absolute():
        path = ROOT / path
    if not path.is_file():
        return {}
    try:
        with path.open("rb") as info_file:
            value = plistlib.load(info_file)
    except (OSError, plistlib.InvalidFileException) as error:
        fail(f"could not read source Info.plist at {path}: {error}")
    return value if isinstance(value, dict) else {}


def resolve_plist_value(value: Any, app_target: dict[str, Any]) -> str:
    if value is None:
        return ""
    value = str(value).strip()
    if value.startswith("$(") and value.endswith(")"):
        return setting(app_target, value[2:-1])
    if value.startswith("${") and value.endswith("}"):
        return setting(app_target, value[2:-1])
    return value


def main() -> None:
    workspaces = sorted(ROOT.glob("*.xcworkspace"))
    projects = sorted(ROOT.glob("*.xcodeproj"))

    if len(workspaces) > 1:
        fail(f"found multiple root workspaces: {', '.join(p.name for p in workspaces)}")
    if workspaces:
        container_flag = "-workspace"
        container_path = workspaces[0]
        listing_key = "workspace"
    elif len(projects) == 1:
        container_flag = "-project"
        container_path = projects[0]
        listing_key = "project"
    elif len(projects) > 1:
        fail(f"found multiple root projects: {', '.join(p.name for p in projects)}")
    else:
        fail("no root .xcworkspace or .xcodeproj found; generate the project first")

    listing = xcodebuild_json([container_flag, str(container_path), "-list", "-json"])
    schemes = listing.get(listing_key, {}).get("schemes", [])
    if not schemes:
        fail(f"no schemes found in {container_path.name}")

    app_scheme_candidates: list[tuple[str, dict[str, Any]]] = []
    for scheme in schemes:
        try:
            target_settings = xcodebuild_json(
                [
                    container_flag,
                    str(container_path),
                    "-scheme",
                    scheme,
                    "-configuration",
                    "Release",
                    "-sdk",
                    "iphoneos",
                    "-showBuildSettings",
                    "-json",
                ]
            )
        except SystemExit:
            continue

        app_targets = []
        for target in target_settings if isinstance(target_settings, list) else []:
            product_type = setting(target, "PRODUCT_TYPE")
            full_product_name = setting(target, "FULL_PRODUCT_NAME")
            if product_type == "com.apple.product-type.application" or full_product_name.endswith(".app"):
                app_targets.append(target)

        if len(app_targets) == 1:
            app_scheme_candidates.append((scheme, app_targets[0]))
        elif app_targets:
            named_targets = [target for target in app_targets if target.get("target") == scheme]
            if len(named_targets) == 1:
                app_scheme_candidates.append((scheme, named_targets[0]))

    exact_matches = [
        (scheme, target)
        for scheme, target in app_scheme_candidates
        if target.get("target") == scheme
    ]
    if len(exact_matches) == 1:
        scheme, app_target = exact_matches[0]
    elif len(exact_matches) > 1:
        fail("multiple schemes exactly match application targets")
    elif len(app_scheme_candidates) == 1:
        scheme, app_target = app_scheme_candidates[0]
    else:
        fail("could not choose one app scheme; candidates: " + ", ".join(s for s, _ in app_scheme_candidates))

    app_target_name = str(app_target.get("target", "")).strip()
    bundle_id = setting(app_target, "PRODUCT_BUNDLE_IDENTIFIER")
    deployment_target = setting(app_target, "IPHONEOS_DEPLOYMENT_TARGET")
    sdkroot = setting(app_target, "SDKROOT")
    app_name = Path(setting(app_target, "FULL_PRODUCT_NAME")).name
    if not app_name:
        product_name = setting(app_target, "PRODUCT_NAME") or app_target_name
        app_name = f"{product_name}.app"

    if not app_target_name or not bundle_id or not deployment_target:
        fail("application target is missing its name, bundle identifier, or iOS deployment target")
    if "iphoneos" not in sdkroot.lower() or "simulator" in sdkroot.lower():
        fail(f"Release SDKROOT is not iPhoneOS: {sdkroot or '(empty)'}")

    source_info = source_info_plist(app_target)
    app_version = (
        setting(app_target, "MARKETING_VERSION")
        or setting(app_target, "INFOPLIST_KEY_CFBundleShortVersionString")
        or resolve_plist_value(source_info.get("CFBundleShortVersionString"), app_target)
    )
    build_number = (
        setting(app_target, "CURRENT_PROJECT_VERSION")
        or setting(app_target, "INFOPLIST_KEY_CFBundleVersion")
        or resolve_plist_value(source_info.get("CFBundleVersion"), app_target)
    )
    if not app_version or not build_number:
        fail("could not determine CFBundleShortVersionString and CFBundleVersion")

    outputs = {
        "container_flag": container_flag,
        "container_path": str(container_path),
        "scheme": scheme,
        "app_target": app_target_name,
        "app_name": app_name,
        "bundle_id": bundle_id,
        "deployment_target": deployment_target,
        "app_version": app_version,
        "build_number": build_number,
        "sdkroot": sdkroot,
    }

    github_output = os.environ.get("GITHUB_OUTPUT")
    if github_output:
        with open(github_output, "a", encoding="utf-8") as output_file:
            for key, value in outputs.items():
                output_file.write(f"{key}={value}\n")

    print(f"Container: {container_flag} {container_path}")
    print(f"Scheme: {scheme}")
    print(f"App target: {app_target_name} ({app_name})")
    print(f"Bundle identifier: {bundle_id}")
    print(f"iOS deployment target: {deployment_target}")
    print(f"Version/build: {app_version} ({build_number})")
    print(f"Device SDK: {sdkroot}")


if __name__ == "__main__":
    main()
