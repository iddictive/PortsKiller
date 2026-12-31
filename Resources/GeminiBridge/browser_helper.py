#!/usr/bin/env python3
"""Isolated Playwright Chromium runner — never touches the user's active Safari."""

from __future__ import annotations

import argparse
import base64
import json
import os
import sys
import stat
import ipaddress
import socket
from urllib.parse import urlsplit
from pathlib import Path
from bridge_paths import STATE_DIR, ensure_state_dir


def main() -> int:
    parser = argparse.ArgumentParser(description="Isolated Chromium automation helper")
    parser.add_argument("--url", required=True)
    parser.add_argument("--action", choices=["snapshot", "screenshot", "click"], default="snapshot")
    parser.add_argument("--selector", default="")
    parser.add_argument("--timeout-sec", type=int, default=30)
    parser.add_argument(
        "--profile-dir",
        default=str(STATE_DIR / "chromium-profile"),
    )
    parser.add_argument("--headless", action="store_true", default=True)
    parser.add_argument("--allowed-host", action="append", default=[])
    parser.add_argument("--allow-click", action="store_true")
    args = parser.parse_args()

    try:
        from playwright.sync_api import sync_playwright  # type: ignore
    except ImportError:
        print(
            json.dumps(
                {
                    "ok": False,
                    "error": (
                        "Playwright not installed. Run: "
                        "pip install playwright && playwright install chromium"
                    ),
                }
            )
        )
        return 1

    profile = Path(args.profile_dir).expanduser()
    if profile == STATE_DIR / "chromium-profile":
        try:
            ensure_state_dir()
        except (OSError, ValueError):
            print(json.dumps({"ok":False,"error":"Unsafe Chromium state directory."}))
            return 1
    profile.mkdir(parents=True, exist_ok=True, mode=0o700)
    st = profile.lstat()
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        print(json.dumps({"ok": False, "error": "Unsafe Chromium profile directory."}))
        return 1
    profile.chmod(0o700)
    if args.action == "click" and not args.allow_click:
        print(json.dumps({"ok": False, "error": "Browser clicks disabled by owner."}))
        return 1
    allowed = {host.lower() for host in args.allowed_host}
    def allowed_url(raw):
        try:
            u = urlsplit(raw)
            if u.scheme not in {"http", "https"} or not u.hostname or u.username or u.password:
                return False
            if u.netloc.lower() not in allowed:
                return False
            # Explicit numeric loopback host/port is allowed only when configured.
            if u.hostname == "127.0.0.1" and u.port and u.netloc.lower() in allowed:
                return True
            for answer in socket.getaddrinfo(u.hostname, u.port or (443 if u.scheme == "https" else 80)):
                if not ipaddress.ip_address(answer[4][0]).is_global:
                    return False
            return True
        except (OSError, ValueError):
            return False
    if not allowed_url(args.url):
        print(json.dumps({"ok": False, "error": "Browser host denied by owner allowlist."}))
        return 1
    timeout_ms = max(1000, args.timeout_sec * 1000)

    try:
        with sync_playwright() as p:
            context = p.chromium.launch_persistent_context(
                user_data_dir=str(profile),
                headless=args.headless,
                viewport={"width": 1280, "height": 800},
                service_workers="block", accept_downloads=False, chromium_sandbox=True,
                args=["--no-first-run", "--disable-dev-shm-usage"],
            )
            try:
                def guard_route(route):
                    if not allowed_url(route.request.url) or (not args.allow_click and route.request.method not in {"GET", "HEAD"}):
                        route.abort()
                        return
                    # Playwright normally invokes route handlers only for the first request in
                    # a redirect chain. Fetch without following redirects; deny redirects.
                    response = None
                    try:
                        response = route.fetch(max_redirects=0, timeout=timeout_ms)
                        if 300 <= response.status < 400:
                            route.abort()
                        else:
                            route.fulfill(response=response)
                    except Exception:
                        route.abort()
                    finally:
                        if response is not None:
                            response.dispose()
                context.route("**/*", guard_route)
                if hasattr(context, "route_web_socket"):
                    context.route_web_socket("**/*", lambda ws: ws.close())
                page = context.new_page()
                page.set_default_timeout(timeout_ms)
                page.goto(args.url, wait_until="domcontentloaded", timeout=timeout_ms)

                if args.action == "click":
                    if not args.selector:
                        raise ValueError("--selector is required for action=click")
                    page.locator(args.selector).first.click(timeout=timeout_ms)
                    page.wait_for_load_state("domcontentloaded", timeout=timeout_ms)

                if args.action == "screenshot":
                    raw = page.screenshot(type="jpeg", quality=75, full_page=False)
                    print(
                        json.dumps(
                            {
                                "ok": True,
                                "engine": "playwright-chromium-isolated",
                                "url": page.url,
                                "title": page.title()[:240],
                                "mime_type": "image/jpeg",
                                "data_base64": base64.b64encode(raw).decode("ascii"),
                                "profile_dir": str(profile),
                            }
                        )
                    )
                    return 0

                text = page.inner_text("body")[:8000]
                links = page.eval_on_selector_all(
                    "a[href]",
                    "els => els.slice(0, 30).map(e => ({text: (e.innerText||'').trim().slice(0,80), href: e.href.slice(0,2048)}))",
                )
                print(
                    json.dumps(
                        {
                            "ok": True,
                            "engine": "playwright-chromium-isolated",
                            "url": page.url,
                            "title": page.title()[:240],
                            "text_excerpt": text,
                            "links": links,
                            "profile_dir": str(profile),
                        },
                        ensure_ascii=False,
                    )
                )
                return 0
            finally:
                context.close()
    except Exception as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
