#!/usr/bin/env python3
"""Keep Xcode project in sync with Swift sources and bundled source plugins.

    python3 sync_project.py
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "BubbleMusicSwift"
PBXPROJ = ROOT / "BubbleMusicSwift.xcodeproj" / "project.pbxproj"
PLUGINS = SRC / "Resources" / "Sources"

MARKER_BUILD = "isa = PBXBuildFile"
MARKER_REF = "isa = PBXFileReference; lastKnownFileType = sourcecode.swift"
MARKER_PRODUCT = "explicitFileType = wrapper.application"
SOURCES_FOLDER_ID = "A10000000000000000000030"
RESOURCES_PHASE_ID = "A10000000000000000000031"
SOURCES_FOLDER_BUILD_ID = "A10000000000000000000032"


def main() -> None:
    lines = PBXPROJ.read_text().splitlines()
    names = sorted(p.name for p in SRC.glob("*.swift") if p.is_file())
    if not names:
        raise SystemExit("No Swift files")

    refs, builds = {}, {}
    for i, name in enumerate(names):
        refs[name] = f"A1000000000000000001{i:04X}"
        builds[name] = f"A1000000000000000002{i:04X}"
    if "BubbleMusicSwiftApp.swift" in refs:
        refs["BubbleMusicSwiftApp.swift"] = "A10000000000000000000002"

    # 1) Replace the Swift build-file / file-reference block (up to product line).
    start = next(i for i, l in enumerate(lines) if MARKER_BUILD in l)
    product = next(i for i, l in enumerate(lines) if MARKER_PRODUCT in l)
    block = [
        f"    {builds[n]} = {{isa = PBXBuildFile; fileRef = {refs[n]}; }};" for n in names
    ] + [
        f'    {refs[n]} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {n}; sourceTree = "<group>"; }};'
        for n in names
    ]
    lines = lines[:start] + block + lines[product:]

    has_plugins = PLUGINS.is_dir()

    # Ensure the resource build-file object exists even if the phase was added
    # by an earlier run (idempotent repair).
    if has_plugins and not any(f"{SOURCES_FOLDER_BUILD_ID} =" in l for l in lines):
        anchor = next(i for i, l in enumerate(lines) if MARKER_BUILD in l)
        lines.insert(anchor,
            f"    {SOURCES_FOLDER_BUILD_ID} = {{isa = PBXBuildFile; fileRef = {SOURCES_FOLDER_ID}; }};")

    # 2) Add the Sources folder reference + resources phase if plugins exist.
    if has_plugins and not any(SOURCES_FOLDER_ID in l for l in lines):
        # Insert folder reference right after the product line.
        product_idx = next(i for i, l in enumerate(lines) if MARKER_PRODUCT in l)
        lines.insert(product_idx + 1,
            f'    {SOURCES_FOLDER_ID} = {{isa = PBXFileReference; lastKnownFileType = folder; path = Resources/Sources; sourceTree = "<group>"; }};')
        # Insert build file for the folder reference (after the last swift build file).
        last_build = next(i for i, l in enumerate(lines) if MARKER_BUILD in l)
        # find end of contiguous build lines
        j = last_build
        while j < len(lines) and MARKER_BUILD in lines[j]:
            j += 1
        lines.insert(j,
            f'    {SOURCES_FOLDER_BUILD_ID} = {{isa = PBXBuildFile; fileRef = {SOURCES_FOLDER_ID}; }};')

        # Add folder ref to the src group children.
        for i, l in enumerate(lines):
            if l.strip() == "path = BubbleMusicSwift;":
                for k in range(i - 1, -1, -1):
                    if "children = (" in lines[k]:
                        indent = lines[k][: len(lines[k]) - len(lines[k].lstrip())]
                        inner = lines[k].split("children = (", 1)[1].split(")", 1)[0].strip()
                        lines[k] = f"{indent}children = ({inner}, {SOURCES_FOLDER_ID});"
                        break
                break

        # Add a PBXResourcesBuildPhase object at top level, right before the
        # target object's opening line (the line containing its ID).
        target_line = "A10000000000000000000009 = {"
        target_idx = next(i for i, l in enumerate(lines)
                          if target_line in l and l.rstrip().endswith("{"))
        resources_obj = [
            f"    {RESOURCES_PHASE_ID} = {{",
            "      isa = PBXResourcesBuildPhase;",
            "      buildActionMask = 2147483647;",
            f"      files = ({SOURCES_FOLDER_BUILD_ID});",
            "      runOnlyForDeploymentPostprocessing = 0;",
            "    };",
        ]
        lines[target_idx:target_idx] = resources_obj

        # Add the phase to the target's buildPhases list.
        for i, l in enumerate(lines):
            if "isa = PBXNativeTarget" in l:
                for k in range(i, min(len(lines), i + 15)):
                    if "buildPhases = (" in lines[k]:
                        inner = lines[k].split("buildPhases = (", 1)[1].split(")", 1)[0].strip()
                        indent = lines[k][: len(lines[k]) - len(lines[k].lstrip())]
                        lines[k] = f"{indent}buildPhases = ({inner}, {RESOURCES_PHASE_ID});"
                        break
                break

    # Replace src group children (swift files) — recompute to include folder ref.
    for i, l in enumerate(lines):
        if l.strip() == "path = BubbleMusicSwift;":
            for j in range(i - 1, -1, -1):
                if "children = (" in lines[j]:
                    indent = lines[j][: len(lines[j]) - len(lines[j].lstrip())]
                    kids = ", ".join(refs[n] for n in names)
                    if has_plugins:
                        kids += f", {SOURCES_FOLDER_ID}"
                    lines[j] = f"{indent}children = ({kids});"
                    break
            break

    # Replace sources-phase files line.
    for i, l in enumerate(lines):
        if "isa = PBXSourcesBuildPhase" in l:
            for j in range(i, min(len(lines), i + 8)):
                if "files = (" in lines[j]:
                    indent = lines[j][: len(lines[j]) - len(lines[j].lstrip())]
                    lines[j] = f"{indent}files = ({', '.join(builds[n] for n in names)});"
                    break
            break

    PBXPROJ.write_text("\n".join(lines) + "\n")
    print(f"Synced {len(names)} Swift files" + (" + Sources folder" if has_plugins else ""))


if __name__ == "__main__":
    main()
