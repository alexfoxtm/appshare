#!/usr/bin/env python3
"""Regenerate the offline Mac sign-in page from its pinned noVNC sources."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import urllib.request


HERE = Path(__file__).resolve().parent
REVISION = "63107bd06d9e1f6136ff21aeda8cd62cbf0d433e"
ARCHIVE_SHA256 = "06dac239be3973ed79a00e357a68aab996e6ed2fd496ee2cc6e6a34020344ac9"
ARCHIVE_URL = f"https://codeload.github.com/novnc/noVNC/tar.gz/{REVISION}"
BUN = "1.4.2"


def csp_hash(contents):
    return base64.b64encode(hashlib.sha256(contents.encode()).digest()).decode()


def design_tokens():
    tokens = json.loads((HERE.parents[1] / "design" / "tokens.json").read_text())
    props = {name: tokens["color"][name]["value"] for name in (
        "canvas", "surface", "control", "divider", "supporting", "text", "action"
    )}
    props["on-action"] = tokens["color"]["onAction"]["value"]
    props["action-pressed"] = tokens["state"]["actionPressed"]["value"]
    props.update({f"space-{name}": f"{px}px" for name, px in tokens["space"].items()})
    layout = {"gutter": "gutter", "control-radius": "controlRadius",
              "card-radius": "cardRadius", "line-gap": "lineGap"}
    props.update({name: f'{tokens["layout"][key]["value"]}px' for name, key in layout.items()})
    props["min-target"] = f'{max(tokens["minTarget"][key]["value"] for key in ("ios", "android"))}px'
    return ":root {\n" + "".join(f"  --{name}: {value};\n" for name, value in props.items()) + "}"


def build(scratch, archive_path):
    archive = scratch / "noVNC.tar.gz"
    if archive_path:
        shutil.copyfile(archive_path, archive)
    else:
        with urllib.request.urlopen(ARCHIVE_URL, timeout=30) as response:
            archive.write_bytes(response.read())
    if hashlib.sha256(archive.read_bytes()).hexdigest() != ARCHIVE_SHA256:
        raise SystemExit("noVNC source archive SHA-256 mismatch")

    upstream = scratch / "noVNC"
    upstream.mkdir()
    subprocess.run(["tar", "-xzf", str(archive), "--strip-components=1", "-C", str(upstream)], check=True)
    for file in ("client.js", "ard-auth.js", "lock-screen.js"):
        shutil.copyfile(HERE / file, scratch / file)
    subprocess.run(["bun", "build", str(scratch / "client.js"), "--target=browser", "--format=esm",
                    "--minify-whitespace", "--minify-syntax", "--outfile", str(scratch / "bundle.js")],
                   cwd=scratch, check=True)

    notices = (HERE / "THIRD_PARTY_NOTICES.txt").read_text()
    script = "".join(f"// {line}\n" for line in notices.splitlines()) + (scratch / "bundle.js").read_text()
    if re.search(r"</script\b", script, re.IGNORECASE):
        raise SystemExit("Unsafe HTML script boundary in generated bundle")
    template = (HERE / "page.html").read_text().replace("__STYLE__", design_tokens())
    style = re.search(r"<style>(.*?)</style>", template, re.DOTALL).group(1)
    return (template.replace("__STYLE_HASH__", csp_hash(style))
                    .replace("__SCRIPT_HASH__", csp_hash(script))
                    .replace("__SCRIPT__", script))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Use an existing copy of the pinned source archive")
    parser.add_argument("--check", action="store_true", help="Check that the shipped page is up to date")
    args = parser.parse_args()
    if subprocess.check_output(["bun", "--version"], text=True).strip() != BUN:
        raise SystemExit(f"Use Bun {BUN} to reproduce the shipped sign-in page")
    scratch_root = Path.home() / "orca" / "tmp"
    scratch_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="appshare-signin-build.", dir=scratch_root) as directory:
        page = build(Path(directory), args.archive)
    output = HERE / "index.html"
    if args.check:
        if output.read_text() != page:
            raise SystemExit("The shipped Mac sign-in page is out of date")
    else:
        output.write_text(page)


if __name__ == "__main__":
    main()
