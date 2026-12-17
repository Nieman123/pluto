"""Summarize what an Android App Bundle costs users to download.

Prints a size table for the arm64 phones most people use, the largest
bundled assets, and appends the same Markdown to the GitHub job summary
when GITHUB_STEP_SUMMARY is set. Sizes are zip-compressed bytes, which is
close to what the Play Store delivers per device (Play may compress further).
"""

import os
import sys
import zipfile

OTHER_ABIS = ("armeabi-v7a", "x86", "x86_64")


def category(name):
    if name.startswith("base/lib/"):
        abi = name.split("/")[2]
        if abi in OTHER_ABIS:
            return None  # Delivered only to other device types.
        if name.endswith("libapp.so"):
            return "Dart app code (libapp.so)"
        if name.endswith("libflutter.so"):
            return "Flutter engine (libflutter.so)"
        return "Other native libraries"
    if name.startswith("base/dex/"):
        return "Android/Java code (dex)"
    if name.endswith((".ttf", ".otf")):
        return "Fonts"
    if name.startswith("base/assets/flutter_assets/shaders/"):
        return "Shaders"
    if name.startswith("base/assets/flutter_assets/"):
        return "Images and other Flutter assets"
    if name.startswith("base/res/"):
        return "Android resources"
    if name.startswith(("BUNDLE-METADATA/", "META-INF/", "BundleConfig")):
        return None  # Not shipped to devices.
    return "Other"


def summarize(path):
    groups, assets = {}, []
    with zipfile.ZipFile(path) as bundle:
        for info in bundle.infolist():
            if info.is_dir():
                continue
            group = category(info.filename)
            if group is None:
                continue
            groups[group] = groups.get(group, 0) + info.compress_size
            if info.filename.startswith("base/assets/flutter_assets/"):
                assets.append((info.compress_size, info.filename[len("base/assets/flutter_assets/"):]))
    assets.sort(reverse=True)
    return groups, assets[:12]


def mb(value):
    return f"{value / 1_000_000:.2f} MB"


def render(path):
    groups, assets = summarize(path)
    total = sum(groups.values())
    lines = [
        "### App size (arm64 phone, estimated download)",
        "",
        f"**Total: {mb(total)}** · bundle file {mb(os.path.getsize(path))}",
        "",
        "| Part | Size |",
        "| --- | ---: |",
    ]
    for name, size in sorted(groups.items(), key=lambda item: -item[1]):
        lines.append(f"| {name} | {mb(size)} |")
    lines += ["", "Largest Flutter assets:", "", "| Asset | Size |", "| --- | ---: |"]
    lines += [f"| {name} | {mb(size)} |" for size, name in assets]
    return "\n".join(lines) + "\n"


def main(argv):
    if len(argv) != 2:
        raise SystemExit("usage: report_bundle_size.py app.aab")
    report = render(argv[1])
    print(report)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as handle:
            handle.write(report)


if __name__ == "__main__":
    main(sys.argv)
