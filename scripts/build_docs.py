#!/usr/bin/env python3
"""Build the public-library DocC catalogs without changing Package.swift."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
MODULES = ("Roost", "RoostTest")


def run(arguments, **kwargs):
    print("+ " + shlex.join(str(argument) for argument in arguments), flush=True)
    return subprocess.run([str(argument) for argument in arguments], check=True, **kwargs)


def build_libraries(scratch):
    # RoostTest depends on Roost. Extracting from these modules directly avoids
    # including re-exported dependencies in the catalogs on Swift Build.
    build = ["swift", "build", "--package-path", ROOT, "--scratch-path", scratch]
    run([*build, "--target", "RoostTest"])
    products = Path(subprocess.check_output([*build, "--show-bin-path"], text=True).strip())
    target = json.loads(subprocess.check_output(["swift", "-print-target-info"]))["target"]["triple"]
    flags = ["-I", products, "-target", target]
    if sys.platform == "darwin":
        flags.extend(["-sdk", subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()])

    # Reuse Swift Build's Clang module maps for package dependencies, including
    # local checkouts. The extractor already knows the SDK's own modules.
    arch = target.split("-")[0]
    intermediates = scratch / "out" / "Intermediates.noindex"
    pattern = f"*.build/{products.name}/**/{arch}/RoostTest-dependencies-*.json"
    dependencies = next(intermediates.glob(pattern), None)
    if dependencies is None:
        raise RuntimeError(f"Missing Swift Build dependency list for RoostTest in {intermediates}")
    for item in json.loads(dependencies.read_text()):
        path = item.get("clangModuleMapPath")
        if path and ("/Sources/" in path or "/GeneratedModuleMaps/" in path):
            flags.extend(["-Xcc", f"-fmodule-map-file={path}"])
    return flags


def main():
    cache_base = Path.home() / "Library/Caches" if sys.platform == "darwin" else Path(
        os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")
    )
    checkout = hashlib.sha256(str(ROOT).encode()).hexdigest()[:16]
    cache = cache_base / "roost-documentation" / checkout
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch-path", type=Path, default=cache / "build",
                        help="SwiftPM build directory (defaults outside the source checkout)")
    parser.add_argument("--output", type=Path, default=cache / "Roost.doccarchive",
                        help="combined documentation archive and static website directory")
    parser.add_argument("--allow-warnings", action="store_true",
                        help="do not fail on DocC warnings, for releases that predate later link fixes")
    parser.add_argument("--hosting-base-path", default="/",
                        help="URL prefix when hosting under a subdirectory, such as /swift-roost/docs")
    args = parser.parse_args()
    scratch = args.scratch_path.expanduser().resolve()
    output = args.output.expanduser().resolve()
    if output.suffix != ".doccarchive":
        parser.error("--output must end in .doccarchive")
    if output.exists() and not (output / "metadata.json").is_file():
        parser.error("--output exists but is not a DocC archive")
    docc = None if sys.platform == "darwin" else shutil.which("docc")
    if docc is None and shutil.which("xcrun"):
        docc = subprocess.check_output(["xcrun", "--find", "docc"], text=True).strip()
    docc = docc or shutil.which("docc")
    if not docc:
        parser.error("DocC is required; select an Xcode or Swift toolchain that includes docc")

    flags = build_libraries(scratch)
    output.parent.mkdir(parents=True, exist_ok=True)

    # Each catalog receives only its own module's graphs. Keep conversion outputs
    # temporary so a failed link check cannot replace a previously built website.
    with tempfile.TemporaryDirectory(prefix="roost-docc-", dir=output.parent) as temporary:
        workspace = Path(temporary)
        archives = []
        for module in MODULES:
            module_graphs = workspace / module
            module_graphs.mkdir()
            run(["swift", "symbolgraph-extract", "-module-name", module, *flags,
                 "-minimum-access-level", "public", "-skip-synthesized-members",
                 "-emit-extension-block-symbols", "-output-dir", module_graphs])
            archive = workspace / f"{module}.doccarchive"
            command = [docc, "convert", ROOT / "Sources" / module / f"{module}.docc",
                 "--additional-symbol-graph-dir", module_graphs,
                 "--output-path", archive,
                 "--fallback-bundle-identifier", f"dev.roost.{module}",
                 "--fallback-default-module-kind", "Library",
                 "--hosting-base-path", args.hosting_base_path,
                 *([] if args.allow_warnings else ["--warnings-as-errors"]), "--analyze",
                 "--enable-experimental-external-link-support"]
            for dependency in archives:
                command.extend(["--dependency", dependency])
            run(command)
            archives.append(archive)
        combined = workspace / "Combined.doccarchive"
        run([docc, "merge", *archives, "--output-path", combined,
             "--synthesized-landing-page-name", "Roost Libraries"])
        previous = workspace / "Previous.doccarchive"
        if output.exists():
            output.rename(previous)
        try:
            combined.rename(output)
        except OSError:
            if previous.exists():
                previous.rename(output)
            raise

    print(f"\nDocumentation: {output}")
    prefix = args.hosting_base_path.strip("/")
    if prefix:
        print(f"Mount this archive at /{prefix}/ on your static host.")
    else:
        serve = ["python3", "-m", "http.server", "8000", "--bind", "127.0.0.1", "--directory", str(output)]
        print("Serve locally: " + shlex.join(serve))
        print("Open: http://127.0.0.1:8000/documentation/")


if __name__ == "__main__":
    try:
        main()
    except (subprocess.CalledProcessError, RuntimeError, OSError) as error:
        print(f"Documentation build failed: {error}", file=sys.stderr)
        sys.exit(1)
