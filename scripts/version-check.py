#!/usr/bin/env python3
"""Weekly version check (05 - Versions - Check): what is newer than what runs.

    version-check.py --pins PINS.json [--root DIR] > summary.md

Reads every version the platform runs:
  - the pins in config/versions.yaml (PINS.json: `strata version show prd
    --output json`): Hearth images, Forge charts, the k3s artifact;
  - every `image: {repository, tag}` in config/forge/modules/*.yaml (Forge
    images no pin covers);
  - portainer_agent_image in deploy/ansible-forge/vars/main.yml;
  - the CLIs in VERSIONS.env the workflows install (strata, Terraform,
    Helm, ansible-core; not Python, whose minor-only pin setup-python
    resolves, nor HAVEN_VERSION, which is ours).
Looks up what exists: image tags with `skopeo list-tags`, chart versions in
the chart repository (index.yaml, or the OCI tags), k3s, strata, Terraform
and Helm in their GitHub releases, ansible-core on PyPI. Prints a Markdown
report for $GITHUB_STEP_SUMMARY.

Only tags of the same shape count: the numbers in a tag vary, the rest must
match (`16.16-alpine` is compared with `16.17-alpine`, never with `17-alpine`,
`16.16` or `16.17-alpine3.22`), so pre-releases and other flavours drop out.
The version is the tag's first dotted number (16.16 in 16.16-alpine, 1.37.4
in v1.37.4-k3s1); "line" is that version without its last number (16, 1.37),
"major" its first number.

Newer versions are information. Exit 1 only when a lookup failed (after the
report, which names it); 2 for bad arguments.

Tests: VERSION_CHECK_TAGS=FILE.json replaces every lookup with FILE's
{"lookup key": [tags...] or "error text"}; the keys are the ones printed in
the report's Source column.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

import yaml

GITHUB_RELEASES = "https://api.github.com/repos/{repo}/releases?per_page=100"
PYPI = "https://pypi.org/pypi/{package}/json"

# VERSIONS.env key -> (component, lookup key). GitHub release tags carry a
# `v` the pin does not (v2.22.0 vs 2.21.1): stripped before comparing.
TOOLS = {
    "STRATA_VERSION": ("strata", "github huybrechtsxyz/strata"),
    "TERRAFORM_VERSION": ("terraform", "github hashicorp/terraform"),
    "HELM_VERSION": ("helm", "github helm/helm"),
    "ANSIBLE_CORE_VERSION": ("ansible-core", "pypi ansible-core"),
}


# ---------------------------------------------------------------------------
# Tag shapes
# ---------------------------------------------------------------------------

def shape(tag: str) -> tuple[str, tuple[int, ...]] | None:
    """The tag's pattern (numbers replaced by N) and its numbers; None for a
    tag with no number (latest, stable)."""
    parts = re.split(r"(\d+)", tag)
    numbers = tuple(int(p) for p in parts[1::2])
    if not numbers:
        return None
    return "N".join(parts[0::2]), numbers


def line_length(tag: str) -> int:
    """How many leading numbers make the line: the tag's first dotted
    version without its last number (at least one)."""
    core = re.search(r"\d+(?:\.\d+)*", tag)
    return max(1, core.group(0).count(".")) if core else 1


def compare(pinned: str, tags: list[str]) -> dict[str, str]:
    """Newest tag of the pinned tag's shape: in its line, its major, at all."""
    own = shape(pinned)
    result = {"line": pinned, "major": pinned, "newest": pinned}
    if own is None:
        return result
    pattern, key = own
    n = line_length(pinned)
    best = {"line": key, "major": key, "newest": key}
    for tag in tags:
        other = shape(tag)
        if other is None or other[0] != pattern or len(other[1]) != len(key):
            continue
        k = other[1]
        for column, same in (("line", k[:n] == key[:n]), ("major", k[:1] == key[:1]), ("newest", True)):
            if same and k > best[column]:
                best[column], result[column] = k, tag
    return result


# ---------------------------------------------------------------------------
# What runs
# ---------------------------------------------------------------------------

def image_repo(ref: str) -> str:
    """docker://-ready repository: caddy -> docker.io/library/caddy."""
    first = ref.split("/")[0]
    if "/" not in ref:
        return f"docker.io/library/{ref}"
    if "." not in first and ":" not in first and first != "localhost":
        return f"docker.io/{ref}"
    return ref


def split_image(ref: str) -> tuple[str, str]:
    name, _, tag = ref.rpartition(":")
    if not name or "/" in tag:
        raise ValueError(f"image without a tag: {ref}")
    return name, tag


def modules(root: Path) -> dict[str, dict]:
    out = {}
    for path in sorted((root / "config").rglob("modules/*.yaml")):
        doc = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        name = (doc.get("meta") or {}).get("name") or path.stem
        out[name] = {"path": path, "spec": doc.get("spec") or {}}
    return out


def find_images(node, path=()):
    """Every {repository, tag} mapping under node, with where it is."""
    if isinstance(node, dict):
        if isinstance(node.get("repository"), str) and node.get("tag") is not None:
            yield path, node["repository"], str(node["tag"])
        for key, value in node.items():
            yield from find_images(value, path + (str(key),))
    elif isinstance(node, list):
        for i, value in enumerate(node):
            yield from find_images(value, path + (str(i),))


def inventory(root: Path, pins_json: dict) -> list[dict]:
    rows = []
    mods = modules(root)
    raw = yaml.safe_load((root / "config" / "versions.yaml").read_text(encoding="utf-8"))
    raw_pins = (raw.get("spec") or {}).get("pins") or {}
    for pin in pins_json["data"]["pins"]:
        category, target, version = pin["category"], pin["target"], str(pin["version"])
        note = []
        if pin.get("status") and pin["status"] != "current":
            note.append(pin["status"])
        available = ((raw_pins.get(category) or {}).get(target) or {}).get("available")
        if available:
            note.append(f"available: {available}")
        row = {"component": target, "where": f"pin {category}", "note": note}
        if category == "images":
            name, tag = split_image(version)
            row.update(kind="image", key=f"image {image_repo(name)}", pinned=tag)
        elif category == "charts":
            source = (mods.get(target) or {}).get("spec", {}).get("source") or {}
            repo = str(source.get("chart_repository", ""))
            chart = str(source.get("chart_name", target))
            if repo.startswith("oci://"):
                row.update(kind="oci-chart", key=f"image {repo[len('oci://'):]}/{chart}")
            else:
                row.update(kind="chart", key=f"chart {repo.rstrip('/')}/index.yaml {chart}")
            row["pinned"] = version
        elif category == "artifacts" and target == "k3s":
            row.update(kind="k3s", key="github k3s-io/k3s", pinned=version)
        else:
            row.update(kind="unknown", key=f"{category} {target}", pinned=version)
        rows.append(row)
    for name, mod in mods.items():
        for path, repo, tag in find_images(mod["spec"].get("configuration") or {}, ("configuration",)):
            rows.append({"component": name, "where": "module " + "/".join(path), "note": [],
                         "kind": "image", "key": f"image {image_repo(repo)}", "pinned": tag})
    agent = root / "deploy" / "ansible-forge" / "vars" / "main.yml"
    if agent.exists():
        ref = (yaml.safe_load(agent.read_text(encoding="utf-8")) or {}).get("portainer_agent_image")
        if ref:
            name, tag = split_image(str(ref))
            rows.append({"component": "portainer-agent", "where": "vars portainer_agent_image", "note": [],
                         "kind": "image", "key": f"image {image_repo(name)}", "pinned": tag})
    env = root / "VERSIONS.env"
    if env.exists():
        for line in env.read_text(encoding="utf-8").splitlines():
            key, sep, value = line.strip().partition("=")
            if sep and key in TOOLS and value:
                component, lookup_key = TOOLS[key]
                rows.append({"component": component, "where": f"VERSIONS.env {key}", "note": [],
                             "kind": "tool", "key": lookup_key, "pinned": value})
    return rows


def without_v(tags: list[str], pinned: str) -> list[str]:
    """v1.2.3 -> 1.2.3 when the pin has no v (release tags vs VERSIONS.env)."""
    if pinned.startswith("v"):
        return tags
    return [t[1:] if re.match(r"v\d", t) else t for t in tags]


# ---------------------------------------------------------------------------
# What exists
# ---------------------------------------------------------------------------

def fetch(url: str, token: str | None = None) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": "haven-version-check"})
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def lookup(key: str) -> list[str]:
    what, _, rest = key.partition(" ")
    if what == "image":
        out = subprocess.run(["skopeo", "list-tags", f"docker://{rest}"],
                             capture_output=True, text=True, timeout=300)
        if out.returncode != 0:
            raise RuntimeError(out.stderr.strip().splitlines()[-1] if out.stderr.strip() else f"skopeo exit {out.returncode}")
        return json.loads(out.stdout).get("Tags") or []
    if what == "chart":
        url, _, chart = rest.rpartition(" ")
        index = yaml.safe_load(fetch(url)) or {}
        return [str(e["version"]) for e in (index.get("entries") or {}).get(chart, [])]
    if what == "github":
        # k3s tags v1.37.4+k3s1; its pins write v1.37.4-k3s1.
        releases = json.loads(fetch(GITHUB_RELEASES.format(repo=rest), os.environ.get("GITHUB_TOKEN")))
        return [r["tag_name"].replace("+", "-") for r in releases if not r.get("prerelease") and not r.get("draft")]
    if what == "pypi":
        # Versions with at least one file that is not yanked; rc/b releases
        # have another shape and drop out in compare().
        releases = json.loads(fetch(PYPI.format(package=rest))).get("releases") or {}
        return [v for v, files in releases.items() if any(not f.get("yanked") for f in files)]
    raise RuntimeError(f"no lookup for {key}")


def lookups(keys: set[str]) -> dict[str, list[str] | str]:
    fixture = os.environ.get("VERSION_CHECK_TAGS")
    if fixture:
        data = json.loads(Path(fixture).read_text(encoding="utf-8"))
        return {k: data.get(k, f"no fixture for {k}") for k in keys}
    found = {}
    for key in sorted(keys):
        try:
            found[key] = lookup(key)
        except Exception as error:  # reported per component, the run fails at the end
            found[key] = f"{type(error).__name__}: {error}"
    return found


# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------

def cell(value: str, pinned: str) -> str:
    return "—" if value == pinned else f"**{value}**"


def report(rows: list[dict], found: dict) -> tuple[str, int]:
    failed = 0
    counts = {"current": 0, "line": 0, "newer": 0}
    lines = ["| Component | Where | Runs | Newest in line | Newest in major | Newest | Note |",
             "|---|---|---|---|---|---|---|"]
    for row in rows:
        tags = found.get(row["key"])
        note = list(row["note"])
        if isinstance(tags, str) or tags is None:
            failed += 1
            note.append(f"lookup failed: {tags}")
            new = {"line": row["pinned"], "major": row["pinned"], "newest": row["pinned"]}
            status = "?"
        else:
            if row["kind"] == "tool":
                tags = without_v(tags, row["pinned"])
            new = compare(row["pinned"], tags)
            if not tags:
                note.append("no tags found")
            if new["line"] != row["pinned"]:
                counts["line"] += 1
                status = "⬆"
            elif new["newest"] != row["pinned"]:
                counts["newer"] += 1
                status = "↗"
            else:
                counts["current"] += 1
                status = "✓"
        lines.append(f"| {status} {row['component']} | {row['where']} | `{row['pinned']}` | "
                     f"{cell(new['line'], row['pinned'])} | {cell(new['major'], row['pinned'])} | "
                     f"{cell(new['newest'], row['pinned'])} | {'; '.join(note)} |")
    head = [
        "### Versions: what is newer than what runs",
        "",
        f"{len(rows)} components: {counts['current']} current (✓), {counts['line']} with a newer "
        f"release in their line (⬆), {counts['newer']} only with a newer minor or major (↗)"
        + (f", **{failed} lookups failed**" if failed else "") + ".",
        "Line = the version without its last number (16 for 16.16, 1.37 for v1.37.4-k3s1), "
        "major = its first number; only tags of the same shape count. Newer is information, "
        "not an error: upgrades go through _update.md.",
        "",
    ]
    return "\n".join(head + lines) + "\n", failed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--pins", required=True, help="strata version show prd --output json")
    parser.add_argument("--root", default=".", help="repository root")
    args = parser.parse_args(argv)
    root = Path(args.root)
    rows = inventory(root, json.loads(Path(args.pins).read_text(encoding="utf-8")))
    found = lookups({row["key"] for row in rows})
    text, failed = report(rows, found)
    sys.stdout.write(text)
    if failed:
        for row in rows:
            if isinstance(found.get(row["key"]), str):
                print(f"::error::{row['component']}: lookup failed ({found[row['key']]})", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
