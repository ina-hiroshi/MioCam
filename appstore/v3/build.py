#!/usr/bin/env python3
"""Build MioCam 3.0.0 App Store artwork from localized simulator captures."""

import argparse
from html import escape
import json
from pathlib import Path
import runpy
from string import Template
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SCREENSHOTS = HERE.parent / "screenshots" / "v3"
UPLOAD = runpy.run_path(str(ROOT / "scripts" / "upload-appstore-metadata.py"))
DEVICES = UPLOAD["MOCKUP_DEVICE_FOLDERS"]

SLIDES = (
    "live_nursery", "live_livingroom", "widgets_home", "widgets_lock",
    "records", "monitor_list", "paired_people", "qr_code",
)


def screen(locale, name, allow_placeholder):
    path = SCREENSHOTS / "raw" / locale / f"{name}.png"
    if path.is_file():
        size = UPLOAD["png_dimensions"](path)
        if name != "widget_large" and size != (1320, 2868):
            raise ValueError(f"{path}: expected 1320x2868, got {size}")
        return f'<img class="screen" src="{path.as_uri()}" alt="{name}">'
    if allow_placeholder:
        return '<div class="placeholder" aria-hidden="true"></div>'
    raise FileNotFoundError(f"Missing capture: {path} (use --placeholder for previews)")


def render(template, locale, captures, captions, number, width, height):
    phone_width = round(min(width * 0.89, height * 0.43))
    if number <= 2:
        content = (
            '<div class="panorama">'
            f'<div class="phone nursery">{captures["live_nursery"]}</div>'
            f'<div class="phone livingroom">{captures["live_livingroom"]}</div></div>'
        )
    else:
        name = SLIDES[number - 1]
        lead, detail = map(escape, captions[name])
        logo = (ROOT / "docs" / "mockups" / "icon.png").as_uri()
        content = (
            f'<header class="caption"><img class="logo" src="{logo}" alt="MioCam">'
            f'<h1><span class="lead">{lead}</span><span class="detail">{detail}</span></h1></header>'
            f'<div class="single"><div class="phone">{captures[name]}</div></div>'
        )
        if name == "widgets_home":
            content += f'<div class="widget">{captures["widget_large"]}</div>'
    return template.substitute(
        locale=locale, number=number, width=width, height=height, content=content,
        phone_width=phone_width, bezel=round(phone_width * 0.022),
        logo_size=round(height * 0.05), lead_size=round(height * 0.053),
        detail_size=round(height * 0.04), panorama_offset=-100 * (number - 1),
        widget_width=round(min(width * 0.86, phone_width * 1.12)),
        widget_radius=round(phone_width * 0.08),
    )


def write_html(directory, allow_placeholder):
    template = Template((HERE / "template.html").read_text(encoding="utf-8"))
    captions = json.loads((HERE / "captions.json").read_text(encoding="utf-8"))
    pages = []
    for locale, localized in captions.items():
        captures = {name: screen(locale, name, allow_placeholder) for name in (*SLIDES, "widget_large")}
        for device, _ in DEVICES:
            width, height = UPLOAD["device_dimensions"](device)
            folder = directory / locale / device
            folder.mkdir(parents=True, exist_ok=True)
            for number in range(1, len(SLIDES) + 1):
                path = folder / f"{number:02}.html"
                path.write_text(render(template, locale, captures, localized, number, width, height), encoding="utf-8")
                pages.append((path, width, height))
    return pages


def export_pngs(directory, pages):
    from playwright.sync_api import sync_playwright

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(channel="chrome")
        page = browser.new_page(device_scale_factor=1)
        for path, width, height in pages:
            page.set_viewport_size({"width": width, "height": height})
            page.goto(path.as_uri(), wait_until="load")
            page.wait_for_function('document.documentElement.dataset.ready === "true"')
            output = SCREENSHOTS / "out" / path.relative_to(directory).with_suffix(".png")
            output.parent.mkdir(parents=True, exist_ok=True)
            page.screenshot(path=output)
        browser.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--placeholder", action="store_true", help="Use gray placeholders for missing captures")
    parser.add_argument("--html-only", action="store_true", help="Write HTML to a temporary directory without Chrome")
    args = parser.parse_args()
    if args.html_only:
        directory = Path(tempfile.mkdtemp(prefix="miocam-v3-html-"))
        pages = write_html(directory, args.placeholder)
        print(f"HTML: {len(pages)} pages → {directory}")
        return
    with tempfile.TemporaryDirectory(prefix="miocam-v3-html-") as temporary:
        directory = Path(temporary)
        pages = write_html(directory, args.placeholder)
        export_pngs(directory, pages)
    print(f"PNG: {len(pages)} screenshots → {SCREENSHOTS / 'out'}")


if __name__ == "__main__":
    main()
