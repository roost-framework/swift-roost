#!/usr/bin/env python3
"""Check the static site's local assets, fragments, and enhancement targets."""
from collections import Counter
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit
import re
import json
import struct
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parent
BASE = "https://roost-framework.github.io/swift-roost/"


class Page(HTMLParser):
    def __init__(self, text):
        super().__init__()
        self.ids = []
        self.urls = []
        self.targets = []
        self.images = []
        self.meta = {}
        self.canonicals = []
        self.feed(text)

    def handle_starttag(self, tag, attributes):
        attrs = dict(attributes)
        if tag == "meta":
            self.meta[attrs.get("name") or attrs.get("property")] = attrs.get("content")
        if tag == "link" and attrs.get("rel") == "canonical":
            self.canonicals.append(attrs.get("href"))
        if "id" in attrs:
            self.ids.append(attrs["id"])
        self.urls.extend(attrs[key] for key in ("href", "src") if key in attrs)
        self.targets.extend(attrs[key] for key in ("data-copy", "data-panel") if key in attrs)
        for key in ("aria-controls", "aria-labelledby", "aria-describedby", "for"):
            self.targets.extend(attrs.get(key, "").split())
        if tag == "img":
            self.images.append(attrs)


errors = []
sitemap = {loc.text for loc in ElementTree.parse(ROOT / "sitemap.xml").iterfind(".//{*}loc")}
for path in ROOT.glob("*.html"):
    source = path.read_text()
    page = Page(source)
    if path.name != "404.html":
        canonical = BASE + ("" if path.name == "index.html" else path.name)
        if canonical not in sitemap or page.canonicals != [canonical] or page.meta.get("og:url") != canonical:
            errors.append(f"{path.name}: inconsistent sitemap or canonical URL")
        if not page.meta.get("description") or not re.search(r"<title>[^<]+</title>", source):
            errors.append(f"{path.name}: missing description or title")
        data = re.search(r'<script type="application/ld\+json">(.*?)</script>', source, re.S)
        if not data or json.loads(data.group(1)).get("url") != canonical:
            errors.append(f"{path.name}: missing or inconsistent structured data")
        image = page.meta.get("og:image", "")
        preview = ROOT / image.removeprefix(BASE)
        if not image.startswith(BASE) or image != page.meta.get("twitter:image") or not preview.is_file():
            errors.append(f"{path.name}: missing or inconsistent sharing image")
        elif preview.read_bytes()[16:24] != struct.pack(">II", 1200, 630):
            errors.append(f"{path.name}: expected a 1200x630 PNG")
    errors.extend(f"{path.name}: duplicate id {key}" for key, count in Counter(page.ids).items() if count > 1)
    errors.extend(f"{path.name}: missing target #{target}" for target in page.targets if target not in page.ids)
    for image in page.images:
        if "alt" not in image:
            errors.append(f"{path.name}: image without alt text: {image.get('src')}")
    for address in page.urls:
        url = urlsplit(address)
        if url.scheme or url.netloc:
            continue
        target = ROOT / (url.path or path.name).removeprefix(urlsplit(BASE).path)
        if url.path and not target.exists():
            errors.append(f"{path.name}: missing file {url.path}")
        if url.fragment and target.is_file() and target.suffix == ".html":
            if url.fragment not in Page(target.read_text()).ids:
                errors.append(f"{path.name}: missing fragment {address}")

for path in ROOT.glob("*.html"):
    # Versions are written at deploy time by stamp_release.py; see README.md.
    text = re.sub(r'<span data-release="[\w.-]+/[\w.-]+">\d+\.\d+\.\d+</span>|<svg.*?</svg>|<path[^>]*>', "", path.read_text(), flags=re.S)
    errors.extend(f"{path.name}: hardcoded version {version}" for version in re.findall(r"\b\d+\.\d+\.\d+\b", text))

for stylesheet in ROOT.glob("*.css"):
    for asset in re.findall(r"url\(['\"]?([^)'\"]+)", stylesheet.read_text()):
        if not urlsplit(asset).scheme and not (stylesheet.parent / asset).is_file():
            errors.append(f"{stylesheet.name}: missing asset {asset}")

for module in (ROOT / "playground").glob("*.mjs"):
    for imported in re.findall(r"from\s+['\"](\.[^'\"]+)['\"]", module.read_text()):
        if not (module.parent / imported).is_file():
            errors.append(f"{module.name}: missing module {imported}")

if errors:
    raise SystemExit("\n".join(errors))
print("Site check passed: local links, fragments, assets, enhancement targets and SEO metadata.")
