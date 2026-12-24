# Configuration file for Sphinx documentation builder
# https://www.sphinx-doc.org/en/master/usage/configuration.html

project = "haven"
author = "Vincent Huybrechts"
copyright = "2026, Vincent Huybrechts"


def _haven_version() -> str:
    """HAVEN_VERSION from ../VERSIONS.env; else the HAVEN_VERSION env var
    (the docs Docker build only sees docs/, see Dockerfile); else "dev"."""
    import os
    from pathlib import Path

    versions = Path(__file__).resolve().parent.parent / "VERSIONS.env"
    if versions.is_file():
        for line in versions.read_text(encoding="utf-8").splitlines():
            key, sep, value = line.partition("=")
            if sep and key.strip() == "HAVEN_VERSION":
                return value.strip()
    return os.environ.get("HAVEN_VERSION") or "dev"


release = _haven_version()
version = release

extensions = [
    "myst_parser",          # Markdown (.md) support
]

templates_path = ["_templates"]
exclude_patterns = ["_build", ".venv", "Thumbs.db", ".DS_Store"]

# MyST settings — enable useful extensions
myst_enable_extensions = [
    "colon_fence",
    "deflist",
    "tasklist",
]

# HTML output
html_theme = "sphinx_rtd_theme"
html_static_path = ["_static"]
html_title = "haven"

# Source file types
source_suffix = {
    ".rst": "restructuredtext",
    ".md": "markdown",
}
