#!/usr/bin/env python3
"""Extensive end-to-end verification of Key Stats GitHub Releases auto-updater.

Runs completely isolated inside .build/ so ~/Applications/Key Stats.app and
~/Library/Application Support/Key Stats/Stats.sqlite are never touched.
Pass --isolated to also avoid the signing keychain, live GitHub and input hardware.
"""

from __future__ import annotations

import argparse
import hashlib
import http.server
import json
import os
import plistlib
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def run(cmd, *, env=None, check=True, capture=True, timeout=120):
    res = subprocess.run(
        cmd,
        env=env,
        check=False,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        text=True,
        timeout=timeout,
    )
    if check and res.returncode != 0:
        raise RuntimeError(
            f"Command failed ({res.returncode}): {cmd}\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}"
        )
    return res


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def plist_version(app_path: Path) -> str:
    with open(app_path / "Contents/Info.plist", "rb") as f:
        return plistlib.load(f)["CFBundleShortVersionString"]


def wait_until(predicate, label: str, timeout: float = 10):
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() >= deadline:
            raise AssertionError(f"Timed out waiting for {label}")
        time.sleep(0.05)


def make_variant_app(
    base_app: Path,
    dest_app: Path,
    *,
    version: str,
    bundle_id: str,
    sign_id: str = "-",
    min_os: str | None = None,
    daemon_binary: Path | None = None,
    corrupt_after_sign: bool = False,
    edge_controls: bool = False,
):
    if dest_app.exists():
        shutil.rmtree(dest_app)
    dest_app.parent.mkdir(parents=True, exist_ok=True)
    run(["/usr/bin/ditto", str(base_app), str(dest_app)])

    outer_plist = dest_app / "Contents/Info.plist"
    helper_app = dest_app / "Contents/Helpers/Key Stats Dashboard.app"
    helper_plist = helper_app / "Contents/Info.plist"
    updater_bin = dest_app / "Contents/Helpers/KeyStatsUpdater"

    for p, bid in [(outer_plist, bundle_id), (helper_plist, bundle_id + ".dashboard")]:
        with open(p, "rb") as f:
            data = plistlib.load(f)
        data["CFBundleShortVersionString"] = version
        data["CFBundleIdentifier"] = bid
        if edge_controls:
            data["KSIncludesEdgeControls"] = True
        else:
            data.pop("KSIncludesEdgeControls", None)
        if min_os is not None:
            data["LSMinimumSystemVersion"] = min_os
        with open(p, "wb") as f:
            plistlib.dump(data, f)

    if daemon_binary is not None:
        shutil.copy2(daemon_binary, dest_app / "Contents/MacOS/KeyStats")
        os.chmod(dest_app / "Contents/MacOS/KeyStats", 0o755)

    for target in [updater_bin, helper_app, dest_app]:
        run(["/usr/bin/codesign", "--force", "--timestamp=none", "--options", "runtime", "--sign", sign_id, str(target)])

    if corrupt_after_sign:
        daemon_bin = dest_app / "Contents/MacOS/KeyStats"
        raw = bytearray(daemon_bin.read_bytes())
        # Flip a byte inside the signed __TEXT/__DATA pages (not trailing alignment padding after LC_CODE_SIGNATURE).
        raw[min(len(raw) - 1, 8192)] ^= 0xFF
        daemon_bin.write_bytes(bytes(raw))
        verify_broken = run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(dest_app)], check=False)
        assert verify_broken.returncode != 0, "Fixture corruption did not invalidate code signature"
    else:
        run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(dest_app)])


def zip_app(app_path: Path, zip_path: Path) -> str:
    if zip_path.exists():
        zip_path.unlink()
    run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app_path), str(zip_path)])
    return sha256_file(zip_path)


def pids_for_app(app_path: Path, subpath: str | None = None) -> list[int]:
    resolved = app_path.resolve()
    relative = resolved.relative_to((ROOT / ".build").resolve())
    assert relative.parts[0].startswith("e2e-updater."), resolved
    prefix = str(resolved) + "/"
    exact = prefix + subpath if subpath else None
    out = run(["/bin/ps", "-axo", "pid=,comm="]).stdout
    found = []
    for line in out.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        pid = int(parts[0])
        comm = parts[1].strip()
        if comm.startswith(prefix) and (exact is None or comm == exact):
            found.append(pid)
    return found


def kill_app_processes(app_path: Path):
    for pid in pids_for_app(app_path):
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline and pids_for_app(app_path):
        time.sleep(0.1)
    for pid in pids_for_app(app_path):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass


class MockGitHubState:
    def __init__(self):
        self.lock = threading.Lock()
        self.mode = "release"  # release, 404, ratelimit
        self.release_json = b"{}"
        self.etag = '"v1"'
        self.files: dict[str, bytes] = {}
        self.redirect_map: dict[str, str] = {}
        self.requests: list[tuple[str, str | None]] = []
        self.authorized: list[tuple[str, str | None, str | None]] = []
        self.edge_json = b"[]"
        self.edge_token = ""
        self.blocked_path: str | None = None
        self.request_started = threading.Event()
        self.resume_request = threading.Event()


def start_mock_server(state: MockGitHubState):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            pass

        def do_GET(self):
            inm = self.headers.get("If-None-Match")
            with state.lock:
                state.requests.append((self.path, inm))
                auth = self.headers.get("Authorization")
                state.authorized.append((self.path, auth, self.headers.get("Accept")))
                edge_json, edge_token = state.edge_json, state.edge_token
                mode = state.mode
                etag = state.etag
                release_json = state.release_json
                redirect = state.redirect_map.get(self.path)
                blob = state.files.get(self.path)
                blocked = self.path == state.blocked_path

            if blocked:
                state.request_started.set()
                if not state.resume_request.wait(timeout=15):
                    self.send_error(504)
                    return

            if self.path.startswith("/repos/private/"):
                # GitHub hides a private repository behind a 404.
                if auth != f"Bearer {edge_token}":
                    self.send_response(404)
                    self.end_headers()
                    self.wfile.write(b'{"message":"Not Found"}')
                    return
                if self.path.startswith("/repos/private/releases?"):
                    self.send_response(200)
                    self.send_header("ETag", etag)
                    self.send_header("Content-Length", str(len(edge_json)))
                    self.end_headers()
                    self.wfile.write(edge_json)
                    return

            if self.path == "/repos/Dodothereal/KeyStats/releases/latest":
                if mode == "404":
                    self.send_response(404)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(b'{"message":"Not Found"}')
                    return
                if mode == "ratelimit":
                    self.send_response(403)
                    self.send_header("X-RateLimit-Remaining", "0")
                    self.send_header("X-RateLimit-Reset", str(int(time.time()) + 1800))
                    self.end_headers()
                    self.wfile.write(b'{"message":"API rate limit exceeded"}')
                    return
                if inm and inm == etag:
                    self.send_response(304)
                    self.send_header("ETag", etag)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("ETag", etag)
                self.send_header("Content-Length", str(len(release_json)))
                self.end_headers()
                self.wfile.write(release_json)
                return

            if redirect is not None:
                self.send_response(302)
                self.send_header("Location", redirect)
                self.end_headers()
                return

            if blob is not None:
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(blob)))
                self.end_headers()
                self.wfile.write(blob)
                return

            self.send_response(404)
            self.end_headers()

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, port


def build_release_payload(
    port: int,
    *,
    tag: str,
    asset_name: str,
    asset_size: int,
    download_path: str,
    api_digest: str | None = None,
    checksum_path: str | None = None,
    checksum_name: str = "SHA256SUMS.txt",
    checksum_size: int = 128,
) -> bytes:
    asset = {
        "name": asset_name,
        "browser_download_url": f"http://127.0.0.1:{port}{download_path}",
        "size": asset_size,
    }
    if api_digest is not None:
        asset["digest"] = f"sha256:{api_digest}"
    assets = [asset]
    if checksum_path is not None:
        assets.append({
            "name": checksum_name,
            "browser_download_url": f"http://127.0.0.1:{port}{checksum_path}",
            "size": checksum_size,
        })
    payload = {
        "tag_name": tag,
        "name": f"Key Stats {tag.lstrip('v')}",
        "body": f"Automated end-to-end test release {tag}.",
        "html_url": f"https://github.com/Dodothereal/KeyStats/releases/tag/{tag}",
        "draft": False,
        "prerelease": False,
        "published_at": "2026-12-26T12:00:00Z",
        "assets": assets,
    }
    return json.dumps(payload).encode("utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--isolated", action="store_true",
                        help="Use a synthetic menu with no hardware access, ad-hoc signing and loopback HTTP only.")
    isolated = parser.parse_args().isolated
    (ROOT / ".build").mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="e2e-updater.", dir=ROOT / ".build"))
    tracked_apps: list[Path] = []
    server = None

    try:
        # Build fresh ad-hoc signed base bundle for test variants.
        build_env = dict(os.environ, KEY_STATS_SIGN_ID="-")
        run(["bash", str(ROOT / "build.sh")], env=build_env)
        base_app = ROOT / ".build/Key Stats.app"
        assert base_app.exists(), "Built app bundle missing"

        # Compile tiny arm64 crashing binary (exits immediately with code 1) for rollback testing.
        crash_src = work / "crash.c"
        crash_src.write_text("int main(void) { return 1; }\n")
        crash_bin = work / "crash_daemon"
        sdk = run(["xcrun", "--show-sdk-path"]).stdout.strip()
        run(["xcrun", "clang", "-isysroot", sdk, "-target", "arm64-apple-macos15.0", str(crash_src), "-o", str(crash_bin)])

        # Compile tiny stubborn process (ignores normal quit for abort test).
        stubborn_src = work / "stubborn.c"
        stubborn_src.write_text("#include <unistd.h>\nint main(void) { for (;;) sleep(1); return 0; }\n")
        stubborn_bin = work / "stubborn_daemon"
        run(["xcrun", "clang", "-isysroot", sdk, "-target", "arm64-apple-macos15.0", str(stubborn_src), "-o", str(stubborn_bin)])

        token = uuid.uuid4().hex[:8]
        test_bid = f"app.devved.keystats.e2etest.{token}"

        # Exercise the production scheduler, pipes, final dashboard check and
        # shouldTerminate() with synthetic input and a controllable save failure.
        menu_bin = work / "fixture-menu"
        run(["xcrun", "swiftc", "-sdk", sdk, "-target", "arm64-apple-macos15.0",
             "-swift-version", "5", "-parse-as-library", "-D", "MENU_TESTING", "-D", "UPDATER_E2E",
             str(ROOT / "Sources/Model.swift"), str(ROOT / "Sources/Store.swift"),
             *map(str, sorted((ROOT / "Sources/Menu").glob("*.swift"))),
             str(ROOT / "Tests/Menu/TrackpadCompanion.swift"), str(ROOT / "Tests/UpdaterTests.swift"),
             "-o", str(menu_bin)])
        fixture_app = work / "Fixture/Key Stats.app"
        make_variant_app(base_app, fixture_app, version="1.0.0", bundle_id=test_bid, daemon_binary=menu_bin)
        if isolated:
            base_app = fixture_app

        home = work / "home"
        updates_dir = home / "Library/Application Support/Key Stats/Updates"
        backups_dir = home / "Library/Application Support/Key Stats/Backups"
        apps_dir = work / "Apps"
        releases_dir = work / "Releases"
        home.mkdir(parents=True)
        apps_dir.mkdir(parents=True)
        releases_dir.mkdir(parents=True)

        installed_app = apps_dir / "Key Stats.app"
        tracked_apps.append(installed_app)
        make_variant_app(base_app, installed_app, version="1.0.0", bundle_id=test_bid, sign_id="-")

        # Prepare v1.2.0 valid release archive.
        v120_app = releases_dir / "v1.2.0/Key Stats.app"
        make_variant_app(base_app, v120_app, version="1.2.0", bundle_id=test_bid, sign_id="-")
        v120_zip = releases_dir / "KeyStats-1.2.0-arm64.zip"
        v120_sha = zip_app(v120_app, v120_zip)

        # Prepare v1.3.0 crashing (but validly signed arm64!) release archive for rollback test.
        v130_app = releases_dir / "v1.3.0/Key Stats.app"
        make_variant_app(
            base_app, v130_app, version="1.3.0", bundle_id=test_bid, sign_id="-", daemon_binary=crash_bin
        )
        v130_zip = releases_dir / "KeyStats-1.3.0-arm64.zip"
        v130_sha = zip_app(v130_app, v130_zip)

        mock = MockGitHubState()
        server, port = start_mock_server(mock)
        api_url = f"http://127.0.0.1:{port}/repos/Dodothereal/KeyStats/releases/latest"

        def make_env(extra: dict[str, str] | None = None):
            e = dict(
                os.environ,
                HOME=str(home),
                CFFIXED_USER_HOME=str(home),
                KEYSTATS_UPDATE_DIR=str(updates_dir),
                KEYSTATS_BACKUP_DIR=str(backups_dir),
                KEYSTATS_UPDATE_API_URL=api_url,
                KEYSTATS_UPDATE_ALLOW_NONPROD="1",
                KEYSTATS_UPDATE_INITIAL_DELAY="1",
                KEYSTATS_UPDATE_DIRECT_LAUNCH="1",
            )
            if extra:
                e.update(extra)
            return e

        updater_bin = installed_app / "Contents/Helpers/KeyStatsUpdater"

        # ------------------------------------------------------------------
        # Scenario 1: HTTP 404, 403 rate limit, 200 + ETag -> 304 Not Modified
        # ------------------------------------------------------------------
        with mock.lock:
            mock.mode = "404"
        res = run([str(updater_bin), "--check", "--force", "--app", str(installed_app)], env=make_env())
        assert "NO_RELEASES" in res.stdout, f"Expected NO_RELEASES, got: {res.stdout}"

        with mock.lock:
            mock.mode = "ratelimit"
        res = run([str(updater_bin), "--check", "--force", "--app", str(installed_app)], env=make_env(), check=False)
        assert res.returncode == 1 and "rate limit" in res.stderr.lower(), f"Expected rate limit error: {res.stderr}"

        sums_bytes = f"{v120_sha}  KeyStats-1.2.0-arm64.zip\n".encode("utf-8")
        with mock.lock:
            mock.mode = "release"
            mock.etag = '"etag-v120"'
            mock.files["/cdn/KeyStats-1.2.0-arm64.zip"] = v120_zip.read_bytes()
            mock.files["/cdn/SHA256SUMS.txt"] = sums_bytes
            mock.redirect_map["/download/v1.2.0/KeyStats-1.2.0-arm64.zip"] = f"http://127.0.0.1:{port}/cdn/KeyStats-1.2.0-arm64.zip"
            mock.redirect_map["/download/v1.2.0/SHA256SUMS.txt"] = f"http://127.0.0.1:{port}/cdn/SHA256SUMS.txt"
            mock.release_json = build_release_payload(
                port,
                tag="v1.2.0",
                asset_name="KeyStats-1.2.0-arm64.zip",
                asset_size=v120_zip.stat().st_size,
                download_path="/download/v1.2.0/KeyStats-1.2.0-arm64.zip",
                api_digest=v120_sha,
                checksum_path="/download/v1.2.0/SHA256SUMS.txt",
                checksum_size=len(sums_bytes),
            )
            mock.requests.clear()

        res1 = run([str(updater_bin), "--check", "--force", "--app", str(installed_app)], env=make_env())
        assert "UPDATE_AVAILABLE version=1.2.0" in res1.stdout, res1.stdout
        res2 = run([str(updater_bin), "--check", "--force", "--app", str(installed_app)], env=make_env())
        assert "UPDATE_AVAILABLE version=1.2.0" in res2.stdout, res2.stdout
        with mock.lock:
            inm_headers = [h for p, h in mock.requests if p.endswith("/releases/latest")]
        assert inm_headers[-1] == '"etag-v120"', f"Expected If-None-Match ETag header, got {inm_headers}"
        print("PASS [1/9]. HTTP 404, rate-limit handling, and ETag/304 conditional caching.")

        # ------------------------------------------------------------------
        # Scenario 2: Security & integrity rejections
        # ------------------------------------------------------------------
        def expect_bg_reject(label: str, expected_substr: str):
            r = run(
                [str(updater_bin), "--background-check", "--force", "--dashboard-open", "--app", str(installed_app)],
                env=make_env(),
                check=False,
            )
            assert r.returncode == 1, f"{label}: expected failure, got rc={r.returncode} stdout={r.stdout} stderr={r.stderr}"
            assert expected_substr.lower() in r.stderr.lower(), f"{label}: expected '{expected_substr}' in stderr: {r.stderr}"

        # 2a. Tampered SHA-256
        bad_bytes = bytearray(v120_zip.read_bytes())
        bad_bytes[len(bad_bytes) // 2] ^= 0x55
        with mock.lock:
            mock.etag = '"etag-bad-sha"'
            mock.files["/cdn/bad-sha.zip"] = bytes(bad_bytes)
            mock.release_json = build_release_payload(
                port, tag="v1.2.1", asset_name="KeyStats-1.2.1-arm64.zip",
                asset_size=len(bad_bytes), download_path="/cdn/bad-sha.zip", api_digest=v120_sha,
            )
        expect_bg_reject("Tampered SHA-256", "sha-256 verification failed")

        # 2b. API digest vs SHA256SUMS.txt disagreement
        wrong_sums = f"{'0' * 64}  KeyStats-1.2.2-arm64.zip\n".encode("utf-8")
        with mock.lock:
            mock.etag = '"etag-conflict"'
            mock.files["/cdn/conflict.zip"] = v120_zip.read_bytes()
            mock.files["/cdn/conflict.sha256"] = wrong_sums
            mock.release_json = build_release_payload(
                port, tag="v1.2.2", asset_name="KeyStats-1.2.2-arm64.zip",
                asset_size=v120_zip.stat().st_size, download_path="/cdn/conflict.zip",
                api_digest=v120_sha, checksum_path="/cdn/conflict.sha256", checksum_size=len(wrong_sums),
            )
        expect_bg_reject("Digest conflict", "sha-256 mismatch")

        # 2c. Untrusted redirect host
        with mock.lock:
            mock.etag = '"etag-redir"'
            mock.redirect_map["/download/evil-redir.zip"] = "https://evil.example.com/KeyStats.zip"
            mock.release_json = build_release_payload(
                port, tag="v1.2.3", asset_name="KeyStats-1.2.3-arm64.zip",
                asset_size=1024, download_path="/download/evil-redir.zip",
            )
        expect_bg_reject("Untrusted redirect", "untrusted")

        # 2d. Version mismatch (tag v1.2.4, bundle Info.plist says 1.2.0)
        with mock.lock:
            mock.etag = '"etag-ver-mismatch"'
            mock.files["/cdn/mismatch.zip"] = v120_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.4", asset_name="KeyStats-1.2.4-arm64.zip",
                asset_size=v120_zip.stat().st_size, download_path="/cdn/mismatch.zip", api_digest=v120_sha,
            )
        expect_bg_reject("Version mismatch", "does not match release tag")

        # 2e. Wrong CFBundleIdentifier
        wrong_id_app = releases_dir / "v1.2.5/Key Stats.app"
        make_variant_app(base_app, wrong_id_app, version="1.2.5", bundle_id="com.evil.fake", sign_id="-")
        wrong_id_zip = releases_dir / "KeyStats-1.2.5-arm64.zip"
        wrong_id_sha = zip_app(wrong_id_app, wrong_id_zip)
        with mock.lock:
            mock.etag = '"etag-wrong-id"'
            mock.files["/cdn/wrong-id.zip"] = wrong_id_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.5", asset_name="KeyStats-1.2.5-arm64.zip",
                asset_size=wrong_id_zip.stat().st_size, download_path="/cdn/wrong-id.zip", api_digest=wrong_id_sha,
            )
        expect_bg_reject("Wrong bundle ID", "bundle identifier mismatch")

        # 2f. A broken signature must take priority over a feature mismatch and
        # must not cause this archive to enter the incompatible-package cache.
        bad_sig_app = releases_dir / "v1.2.6/Key Stats.app"
        make_variant_app(base_app, bad_sig_app, version="1.2.6", bundle_id=test_bid,
                         edge_controls=True, corrupt_after_sign=True)
        bad_sig_zip = releases_dir / "KeyStats-1.2.6-arm64.zip"
        bad_sig_sha = zip_app(bad_sig_app, bad_sig_zip)
        with mock.lock:
            mock.etag = '"etag-bad-sig"'
            mock.files["/cdn/bad-sig.zip"] = bad_sig_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.6", asset_name="KeyStats-1.2.6-arm64.zip",
                asset_size=bad_sig_zip.stat().st_size, download_path="/cdn/bad-sig.zip", api_digest=bad_sig_sha,
            )
        expect_bg_reject("Broken code signature", "code signature verification failed")
        assert not json.loads((updates_dir / "state.json").read_text()).get("incompatiblePackage")

        # 2g. Incompatible LSMinimumSystemVersion
        high_os_app = releases_dir / "v1.2.7/Key Stats.app"
        make_variant_app(base_app, high_os_app, version="1.2.7", bundle_id=test_bid, sign_id="-", min_os="99.0")
        high_os_zip = releases_dir / "KeyStats-1.2.7-arm64.zip"
        high_os_sha = zip_app(high_os_app, high_os_zip)
        with mock.lock:
            mock.etag = '"etag-high-os"'
            mock.files["/cdn/high-os.zip"] = high_os_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.7", asset_name="KeyStats-1.2.7-arm64.zip",
                asset_size=high_os_zip.stat().st_size, download_path="/cdn/high-os.zip", api_digest=high_os_sha,
            )
        expect_bg_reject("High minimum OS", "requires macOS 99.0")

        # 2h. Symlink escape inside zip
        sym_app = releases_dir / "v1.2.8/Key Stats.app"
        make_variant_app(base_app, sym_app, version="1.2.8", bundle_id=test_bid, sign_id="-")
        os.symlink("/etc/hosts", sym_app / "Contents/Resources/escape")
        sym_zip = releases_dir / "KeyStats-1.2.8-arm64.zip"
        sym_sha = zip_app(sym_app, sym_zip)
        with mock.lock:
            mock.etag = '"etag-symlink"'
            mock.files["/cdn/symlink.zip"] = sym_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.8", asset_name="KeyStats-1.2.8-arm64.zip",
                asset_size=sym_zip.stat().st_size, download_path="/cdn/symlink.zip", api_digest=sym_sha,
            )
        expect_bg_reject("Symlink escape", "symlink outside")
        # 2i. Updating a full installation with a statistics-only bundle
        # must preserve the engine and permission identity already installed.
        full_app = work / "Controls" / "Key Stats.app"
        make_variant_app(base_app, full_app, version="1.0.0", bundle_id=test_bid, edge_controls=True)
        full_updates = work / "controls-updates"
        full_env = make_env({"KEYSTATS_UPDATE_DIR": str(full_updates)})
        full_check = [str(updater_bin), "--background-check", "--dashboard-open", "--app", str(full_app)]
        package_path = "/cdn/feature-check.zip"
        with mock.lock:
            mock.etag = '"etag-full-to-base"'
            mock.requests.clear()
            mock.files[package_path] = v120_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.0", asset_name="KeyStats-1.2.0-arm64.zip",
                asset_size=v120_zip.stat().st_size, download_path=package_path, api_digest=v120_sha,
            )
        blocked = run(full_check + ["--force"], env=full_env, check=False)
        assert blocked.returncode == 1 and "lacks Edge Controls" in blocked.stderr, blocked
        assert plist_version(full_app) == "1.0.0"
        # A six-hour poll reuses cached metadata. A forced refresh can return
        # 304 or a new ETag with the same digest. None should fetch the zip again.
        run(full_check, env=full_env)
        run(full_check + ["--force"], env=full_env)
        with mock.lock:
            mock.etag = '"etag-edited-notes"'
        run(full_check + ["--force"], env=full_env)
        with mock.lock:
            assert sum(p == package_path for p, _ in mock.requests) == 1, mock.requests
        rejected = json.loads((full_updates / "state.json").read_text())
        assert rejected["incompatiblePackage"]["sha256"] == v120_sha
        assert not rejected.get("failedVersion") and not rejected.get("stagedVersion"), rejected

        # The same version, name and URL can be republished with a matching digest.
        full_v120 = releases_dir / "v1.2.0-full/Key Stats.app"
        make_variant_app(base_app, full_v120, version="1.2.0", bundle_id=test_bid, edge_controls=True)
        full_zip = releases_dir / "KeyStats-1.2.0-with-edges-arm64.zip"
        full_sha = zip_app(full_v120, full_zip)
        with mock.lock:
            mock.etag = '"etag-same-tag-fixed"'
            mock.files[package_path] = full_zip.read_bytes()
            mock.release_json = build_release_payload(
                port, tag="v1.2.0", asset_name=v120_zip.name, asset_size=full_zip.stat().st_size,
                download_path=package_path, api_digest=full_sha,
            )
        run(full_check + ["--force"], env=full_env)
        corrected = json.loads((full_updates / "state.json").read_text())
        assert corrected["stagedSHA256"] == full_sha and not corrected.get("incompatiblePackage")
        # A filename cannot opt a statistics-only installation into a full build.
        expect_bg_reject("Unexpected Edge Controls", "includes Edge Controls")

        # Both packages published together, with the opposite build first.
        # Switching builds in the same data directory must invalidate a cached choice.
        with mock.lock:
            mock.etag = '"etag-both-builds"'
            payload = json.loads(build_release_payload(
                port, tag="v1.2.0", asset_name=v120_zip.name, asset_size=v120_zip.stat().st_size,
                download_path="/cdn/KeyStats-1.2.0-arm64.zip", api_digest=v120_sha,
            ))
            payload["assets"].append({
                "name": full_zip.name, "browser_download_url": f"http://127.0.0.1:{port}{package_path}",
                "size": full_zip.stat().st_size, "digest": "sha256:" + full_sha,
            })
            mock.release_json = json.dumps(payload).encode()
            mock.requests.clear()
        run(full_check + ["--force"], env=full_env)
        full_state = json.loads((full_updates / "state.json").read_text())
        assert full_state["stagedSHA256"] == full_sha and full_state["latestRelease"]["assetName"] == full_zip.name
        run([str(updater_bin), "--background-check", "--dashboard-open", "--app", str(installed_app)], env=full_env)
        base_state = json.loads((full_updates / "state.json").read_text())
        assert base_state["stagedSHA256"] == v120_sha and base_state["latestRelease"]["assetName"] == v120_zip.name
        print("PASS. Feature mismatch cache, same-version replacement, and signed package selection for both builds.")

        # Builds with Edge Controls read a private list with the GitHub CLI's
        # sign-in. Storage is another host and must never receive it.
        store = MockGitHubState()
        store.files["/blob.zip"] = full_zip.read_bytes()
        store_server, store_port = start_mock_server(store)
        try:
            token = "gho_" + uuid.uuid4().hex
            stub = work / "gh-stub"
            stub.write_text(f"#!/bin/sh\n[ \"$1 $2\" = 'auth token' ] || exit 2\necho {token}\n")
            stub.chmod(0o755)
            api = f"http://127.0.0.1:{port}/repos/private/releases"
            with mock.lock:
                mock.etag = '"etag-edge"'
                mock.edge_token = token
                mock.redirect_map["/repos/private/releases/assets/7"] = f"http://127.0.0.1:{store_port}/blob.zip"
                mock.edge_json = json.dumps([
                    {"tag_name": "v9.0.0", "html_url": "https://github.com/x", "draft": False, "prerelease": False, "assets": []},
                    {"tag_name": "key-stats-v1.2.0", "html_url": "https://github.com/x", "draft": False, "prerelease": False,
                     "assets": [{"name": full_zip.name, "size": full_zip.stat().st_size, "digest": "sha256:" + full_sha,
                                 "url": f"{api}/assets/7", "browser_download_url": "https://github.com/x/y.zip"}]},
                ]).encode()
                mock.authorized.clear()
            edge_updates = work / "edge-updates"
            edge_env = make_env({"KEYSTATS_UPDATE_DIR": str(edge_updates), "KEYSTATS_UPDATE_GH": str(stub),
                                 "KEYSTATS_UPDATE_API_URL": api + "?per_page=30"})
            for key in ("GH_TOKEN", "GITHUB_TOKEN"):
                edge_env.pop(key, None)
            run(full_check + ["--force"], env=edge_env)
            edge_state = json.loads((edge_updates / "state.json").read_text())
            assert edge_state["stagedSHA256"] == full_sha and edge_state["latestRelease"]["version"] == "1.2.0", edge_state
            with mock.lock, store.lock:
                assert [a for _, a, _ in mock.authorized] == [f"Bearer {token}"] * 2, mock.authorized
                assert mock.authorized[1][2] == "application/octet-stream", mock.authorized
                assert store.authorized and all(a is None for _, a, _ in store.authorized), store.authorized
            written = b"".join(p.read_bytes() for p in edge_updates.rglob("*") if p.is_file() and p.suffix in {".json", ".log"})
            assert token.encode() not in written, "The sign-in was written to disk"
            # An installation that just checked the old channel must ask the new
            # one on its next scheduled check, without --force.
            moved = work / "moved-updates"
            moved.mkdir()
            stale = {k: v for k, v in edge_state.items() if not k.startswith("staged") and k not in ("source", "latestRelease")}
            stale.update(etag='"etag-edge"', lastCheckedAt=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
            (moved / "state.json").write_text(json.dumps(stale))
            run(full_check, env=dict(edge_env, KEYSTATS_UPDATE_DIR=str(moved)))
            assert json.loads((moved / "state.json").read_text())["stagedSHA256"] == full_sha
            # Without a sign-in, explain what is missing and keep the app.
            for gh in ("", "/usr/bin/false"):
                missing = run(full_check[:1] + ["--check", "--force"] + full_check[full_check.index("--app"):],
                              env=dict(edge_env, KEYSTATS_UPDATE_GH=gh), check=False)
                assert missing.returncode == 1 and "gh auth login" in missing.stderr, missing.stderr
            stub.write_text("#!/bin/sh\necho gho_expired_but_well_formed\n")
            expired = run(full_check[:1] + ["--check", "--force"] + full_check[full_check.index("--app"):], env=edge_env, check=False)
            assert expired.returncode == 1 and "gh auth login" in expired.stderr, expired.stderr
        finally:
            store_server.shutdown()
            store_server.server_close()
        print("PASS. Private Edge Controls channel, tag filtering, redirect without sign-in and missing access.")
        print("PASS [2/9]. Integrity, redirect, signature, OS, symlink and bidirectional feature rejections.")

        # ------------------------------------------------------------------
        # Scenario 3: Non-writable target directory refuses silent auto-install
        # ------------------------------------------------------------------
        ro_dir = work / "ReadOnlyApps"
        ro_app = ro_dir / "Key Stats.app"
        make_variant_app(base_app, ro_app, version="1.0.0", bundle_id=test_bid, daemon_binary=stubborn_bin)
        with mock.lock:
            mock.etag = '"etag-v120-ro"'
            mock.release_json = build_release_payload(
                port, tag="v1.2.0", asset_name="KeyStats-1.2.0-arm64.zip",
                asset_size=v120_zip.stat().st_size,
                download_path="/download/v1.2.0/KeyStats-1.2.0-arm64.zip",
                api_digest=v120_sha,
                checksum_path="/download/v1.2.0/SHA256SUMS.txt",
                checksum_size=len(sums_bytes),
            )
        ro_updates = work / "ro-updates"
        ro_env = make_env({"KEYSTATS_UPDATE_DIR": str(ro_updates)})
        # Supply a valid live PID so the no-menu guard cannot mask either veto.
        ro_proc = subprocess.Popen([str(ro_app / "Contents/MacOS/KeyStats")], env=ro_env)
        try:
            ro_check = [str(ro_app / "Contents/Helpers/KeyStatsUpdater"), "--background-check", "--force",
                        "--app", str(ro_app), "--daemon-pid", str(ro_proc.pid)]
            os.chmod(ro_dir, 0o555)
            r = run(ro_check, env=ro_env, check=False)
            assert r.returncode == 0, f"Read-only dir should stage without applying (rc=0), got {r.returncode}: {r.stderr}"
            os.chmod(ro_dir, 0o755)
            run(ro_check + ["--dashboard-open"], env=ro_env)
            assert plist_version(ro_app) == "1.0.0" and ro_proc.poll() is None
            assert not list((ro_updates / "staging").glob("apply-*"))
            assert json.loads((ro_updates / "state.json").read_text())["stagedSHA256"] == v120_sha
        finally:
            os.chmod(ro_dir, 0o755)
            if ro_proc.poll() is None:
                ro_proc.terminate()
            ro_proc.wait(timeout=5)
        print("PASS [3/9]. Non-writable target directory refuses automatic replacement cleanly.")

        # A check with no verified menu PID is stage-only, even for a writable target.
        no_menu = work / "no-menu-updates"
        for pid_args in [[], ["--daemon-pid", "0"], ["--daemon-pid", "999999"]]:
            run([str(updater_bin), "--background-check", "--force", "--app", str(installed_app), *pid_args],
                env=make_env({"KEYSTATS_UPDATE_DIR": str(no_menu)}))
        assert not list((no_menu / "staging").glob("apply-*"))
        assert json.loads((no_menu / "state.json").read_text())["stagedSHA256"] == v120_sha

        # Force the precise race: the real HTTP download has begun with the
        # dashboard closed. Hold it until the menu has spawned a dashboard.
        # Then repeat with a failed save vetoing the menu's own quit request.
        for reason in ("dashboard", "save", "later-quit"):
            veto_app = work / reason / "Key Stats.app"
            tracked_apps.append(veto_app)
            make_variant_app(fixture_app, veto_app, version="1.0.0", bundle_id=test_bid)
            veto_updates = work / f"{reason}-updates"
            veto_backups = work / f"{reason}-backups"
            veto_updates.mkdir()
            if reason == "save":
                (veto_updates / "fail-save").touch()
            with mock.lock:
                mock.request_started.clear()
                mock.resume_request.clear()
                mock.blocked_path = "/cdn/KeyStats-1.2.0-arm64.zip"
            process = subprocess.Popen(
                [str(veto_app / "Contents/MacOS/KeyStats"), "--background"], start_new_session=True,
                env=make_env({"KEYSTATS_UPDATE_DIR": str(veto_updates), "KEYSTATS_BACKUP_DIR": str(veto_backups),
                              "KEYSTATS_UPDATE_INITIAL_DELAY": "0", "KEYSTATS_UPDATE_POLL_INTERVAL": "3600"}),
            )
            try:
                assert mock.request_started.wait(timeout=10), f"Missing download for {reason} veto: {process.poll()}"
                if reason != "save":
                    process.send_signal(signal.SIGUSR1)
                    wait_until((veto_updates / "dashboard-ready").exists, "dashboard open during download")
                mock.resume_request.set()
                completion = veto_updates / "completion"
                wait_until(completion.exists, f"menu completion after {reason} veto")
                assert completion.read_text() == ("refused" if reason == "save" else "deferred")
                if reason == "later-quit":
                    # A user's normal quit just after the veto is not approval.
                    process.send_signal(signal.SIGUSR2)
                    assert process.wait(timeout=5) == 0
                log = veto_updates / "update.log"
                wait_until(lambda: "Deferred automatic update" in log.read_text()
                           and not list((veto_updates / "staging").glob("apply-*")),
                           f"silent cancellation after {reason} veto", timeout=22)
                if reason != "later-quit":
                    assert process.poll() is None, log.read_text()
                assert plist_version(veto_app) == "1.0.0", log.read_text()
                state = json.loads((veto_updates / "state.json").read_text())
                assert state.get("stagedVersion") == "1.2.0" and not state.get("lastError") and not state.get("failedVersion")
                assert not veto_backups.exists() and not list(veto_app.parent.glob(".KeyStats-update.*"))
                assert (veto_updates / "dashboard-ready").exists()
            finally:
                mock.resume_request.set()
                with mock.lock:
                    mock.blocked_path = None
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=5)
                kill_app_processes(veto_app)
            print(f"PASS. Slow background check, {reason} veto, no termination request, backup, swap or failure.")

        # ------------------------------------------------------------------
        # Scenario 4: FULL live end-to-end automatic background update (1.0.0 -> 1.2.0)
        # ------------------------------------------------------------------
        if updates_dir.exists():
            shutil.rmtree(updates_dir)
        db_dir = home / "Library/Application Support/Key Stats"
        db_dir.mkdir(parents=True, exist_ok=True)
        db_path = db_dir / "Stats.sqlite"
        with sqlite3.connect(db_path) as db:
            db.execute(
                "CREATE TABLE IF NOT EXISTS sums(h INTEGER, k INTEGER, n INTEGER, ms INTEGER, "
                "releases INTEGER, repeats INTEGER, PRIMARY KEY(h,k)) WITHOUT ROWID"
            )
            db.execute("CREATE TABLE IF NOT EXISTS pace(h INTEGER PRIMARY KEY, active INTEGER, peak INTEGER, presses INTEGER)")
            db.execute("CREATE TABLE IF NOT EXISTS runs(date REAL, seconds REAL, n INTEGER, peak INTEGER)")
            db.execute("INSERT INTO sums VALUES(480000, 0, 777, 12345, 777, 5)")
            db.execute("INSERT INTO pace VALUES(480000, 12, 99, 777)")

        with mock.lock:
            mock.etag = '"etag-v120-live"'
            mock.release_json = build_release_payload(
                port,
                tag="v1.2.0",
                asset_name="KeyStats-1.2.0-arm64.zip",
                asset_size=v120_zip.stat().st_size,
                download_path="/download/v1.2.0/KeyStats-1.2.0-arm64.zip",
                api_digest=v120_sha,
                checksum_path="/download/v1.2.0/SHA256SUMS.txt",
                checksum_size=len(sums_bytes),
            )

        # Let both automatic updates run from the menu's own timer. Only the
        # menu is allowed to decide to exit after receiving status 42.
        # Direct launch inherits the runner's external-volume TCC grant so macOS never pops a
        # Removable Volumes prompt for .build/ on /Volumes/externalssd.
        updates_dir.mkdir(parents=True, exist_ok=True)
        config_path = updates_dir / "config.json"
        config_path.write_text(json.dumps({"autoCheck": True, "autoInstall": True, "checkIntervalSeconds": 0}))
        launch_env = make_env({"KEYSTATS_UPDATE_POLL_INTERVAL": "3"})
        v100_proc = subprocess.Popen(
            [str(installed_app / "Contents/MacOS/KeyStats"), "--background"],
            env=launch_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        initial_pid = v100_proc.pid
        time.sleep(0.3)
        assert v100_proc.poll() is None, f"Initial v1.0.0 daemon exited early ({v100_proc.returncode})"

        # Wait for automatic background update to complete: 1.0.0 -> 1.2.0 + new PID running!
        deadline = time.monotonic() + 40
        updated_ok = False
        while time.monotonic() < deadline:
            v100_proc.poll()  # Reap the original daemon before testing for PID absence.
            state_file = updates_dir / "state.json"
            if state_file.exists():
                try:
                    st = json.loads(state_file.read_text())
                    if st.get("lastInstalledVersion") == "1.2.0":
                        cur_pids = pids_for_app(installed_app, "Contents/MacOS/KeyStats")
                        if cur_pids and initial_pid not in cur_pids and plist_version(installed_app) == "1.2.0":
                            updated_ok = True
                            break
                except Exception:
                    pass
            time.sleep(0.25)

        if not updated_ok:
            log_text = (updates_dir / "update.log").read_text() if (updates_dir / "update.log").exists() else "<no log>"
            raise RuntimeError(f"Live background auto-update 1.0.0 -> 1.2.0 did not complete.\nUpdate log:\n{log_text}")

        run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(installed_app)])
        backup_zips = list(backups_dir.glob("KeyStats-1.0.0-*.zip"))
        assert backup_zips, f"Expected backup zip of 1.0.0 in {backups_dir}"
        leftovers = [p for p in apps_dir.iterdir() if p.name.startswith(".KeyStats-update.")]
        assert not leftovers, f"Unexpected staging leftovers: {leftovers}"
        with sqlite3.connect(db_path) as db:
            row = db.execute("SELECT n, ms FROM sums WHERE h=480000 AND k=0").fetchone()
            assert row == (777, 12345), f"SQLite history altered during update: {row}"
        v120_pids = pids_for_app(installed_app, "Contents/MacOS/KeyStats")
        assert v120_pids and v120_pids[0] != initial_pid
        v120_pid = v120_pids[0]
        print(f"PASS [4/9]. Live background auto-update 1.0.0 (pid {initial_pid}) -> 1.2.0 (pid {v120_pid}), backup & SQLite intact.")

        # ------------------------------------------------------------------
        # Scenario 5: Live automatic rollback on crashing v1.3.0 + anti-crash-loop
        # ------------------------------------------------------------------
        sums_130 = f"{v130_sha}  KeyStats-1.3.0-arm64.zip\n".encode("utf-8")
        with mock.lock:
            mock.etag = '"etag-v130-crash"'
            mock.files["/cdn/KeyStats-1.3.0-arm64.zip"] = v130_zip.read_bytes()
            mock.files["/cdn/SHA256SUMS-130.txt"] = sums_130
            mock.release_json = build_release_payload(
                port,
                tag="v1.3.0",
                asset_name="KeyStats-1.3.0-arm64.zip",
                asset_size=v130_zip.stat().st_size,
                download_path="/cdn/KeyStats-1.3.0-arm64.zip",
                api_digest=v130_sha,
                checksum_path="/cdn/SHA256SUMS-130.txt",
                checksum_size=len(sums_130),
            )

        # The relaunched 1.2.0 must approve its own quit. The detached helper
        # then tries 1.3.0, detects its crash and restores 1.2.0.
        deadline = time.monotonic() + 40
        rolled_back = False
        while time.monotonic() < deadline:
            st = json.loads((updates_dir / "state.json").read_text())
            if st.get("failedVersion") == "1.3.0" and "rolled back" in (st.get("lastError") or "").lower():
                cur_pids = pids_for_app(installed_app, "Contents/MacOS/KeyStats")
                if cur_pids and plist_version(installed_app) == "1.2.0":
                    rolled_back = True
                    break
            time.sleep(0.25)

        if not rolled_back:
            log_text = (updates_dir / "update.log").read_text() if (updates_dir / "update.log").exists() else "<no log>"
            raise RuntimeError(f"Automatic rollback on crashing v1.3.0 did not complete.\nUpdate log:\n{log_text}")

        run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(installed_app)])
        restored_pid = pids_for_app(installed_app, "Contents/MacOS/KeyStats")[0]
        assert restored_pid != v120_pid
        config_path.write_text(json.dumps({"autoCheck": False, "autoInstall": True, "checkIntervalSeconds": 0}))

        # Anti-crash-loop: subsequent background check must skip previously failed 1.3.0 (rc=0, not 42).
        r_loop = run(
            [
                str(installed_app / "Contents/Helpers/KeyStatsUpdater"),
                "--background-check",
                "--force",
                "--app",
                str(installed_app),
                "--daemon-pid",
                str(restored_pid),
            ],
            env=make_env(),
            check=False,
        )
        assert r_loop.returncode == 0, f"Expected crash-loop guard rc=0, got {r_loop.returncode}"
        assert restored_pid in pids_for_app(installed_app, "Contents/MacOS/KeyStats")
        kill_app_processes(installed_app)
        print("PASS [5/9]. Live automatic rollback from crashing v1.3.0 -> restored v1.2.0 and anti-crash-loop guard.")

        # ------------------------------------------------------------------
        # Scenario 6: Clean-quit refusal aborts update safely without force-killing
        # ------------------------------------------------------------------
        stubborn_app = work / "StubbornApps/Key Stats.app"
        tracked_apps.append(stubborn_app)
        make_variant_app(
            base_app, stubborn_app, version="1.0.0", bundle_id=test_bid, sign_id="-", daemon_binary=stubborn_bin
        )
        stub_updates = work / "stubborn-updates"
        stub_backups = work / "stubborn-backups"
        stub_updates.mkdir(parents=True)
        stub_proc = subprocess.Popen([str(stubborn_app / "Contents/MacOS/KeyStats")])
        try:
            plan_path = stub_updates / "plan.json"
            plan_path.write_text(json.dumps({
                "targetAppPath": str(stubborn_app),
                "stagedAppPath": str(v120_app),
                "expectedVersion": "1.2.0",
                "previousVersion": "1.0.0",
                "targetBundleID": test_bid,
                "expectedDaemonPID": stub_proc.pid,
                "relaunchBackground": True,
                "allowConfirmationSigning": False,
                "updatesDirPath": str(stub_updates),
                "backupsDirPath": str(stub_backups),
                "stagingRootToClean": None,
                "relaunchArgs": None,
            }))
            r_abort = run(
                [str(base_app / "Contents/Helpers/KeyStatsUpdater"), "--apply", str(plan_path)],
                env=make_env({"KEYSTATS_UPDATE_DIR": str(stub_updates), "KEYSTATS_BACKUP_DIR": str(stub_backups)}),
                check=False,
            )
            assert r_abort.returncode == 1 and "did not quit cleanly" in r_abort.stderr.lower(), r_abort.stderr
            assert stub_proc.poll() is None, "Updater must NEVER force-kill an app that refuses clean quit"
            assert plist_version(stubborn_app) == "1.0.0", "App must remain untouched after aborted update"
            assert not [p for p in stubborn_app.parent.iterdir() if p.name.startswith(".KeyStats-update.")]
        finally:
            stub_proc.terminate()
            stub_proc.wait(timeout=5)

        # A failed relaunch can also leave another helper inside the new
        # bundle. Hold a real helper in a loopback request through rollback.
        plan = json.loads(plan_path.read_text())
        plan.update(stagedAppPath=str(v130_app), expectedVersion="1.3.0", expectedDaemonPID=None)
        plan_path.write_text(json.dumps(plan))
        with mock.lock:
            mock.request_started.clear()
            mock.resume_request.clear()
            mock.blocked_path = "/repos/Dodothereal/KeyStats/releases/latest"
        apply = subprocess.Popen(
            [str(base_app / "Contents/Helpers/KeyStatsUpdater"), "--apply", str(plan_path)],
            env=make_env(), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        blocker = None
        try:
            def swapped():
                try:
                    return plist_version(stubborn_app) == "1.3.0"
                except FileNotFoundError:
                    return False

            wait_until(swapped, "crashing version installed")
            blocker = subprocess.Popen(
                [str(stubborn_app / "Contents/Helpers/KeyStatsUpdater"), "--check", "--force", "--app", str(stubborn_app)],
                env=make_env({"KEYSTATS_UPDATE_DIR": str(work / "rollback-blocker")}),
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            assert mock.request_started.wait(timeout=5)
            _, error = apply.communicate(timeout=18)
            assert apply.returncode == 1 and "Rollback cancelled" in error, error
            assert blocker.poll() is None and plist_version(stubborn_app) == "1.3.0"
            previous = list(stubborn_app.parent.glob(".KeyStats-update.*/previous.app"))
            assert len(previous) == 1 and plist_version(previous[0]) == "1.0.0"
        finally:
            mock.resume_request.set()
            with mock.lock:
                mock.blocked_path = None
            if blocker:
                blocker.wait(timeout=5)
            apply.wait(timeout=20)
        print("PASS [6/9]. Refused quit prevents swap, and a live helper prevents rollback from moving either app.")

        # ------------------------------------------------------------------
        # Scenario 7: Real Apple Development vs ad-hoc signing compatibility
        # ------------------------------------------------------------------
        ident_out = "" if isolated else run(
            ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], check=False
        ).stdout
        dev_id = None
        for line in ident_out.splitlines():
            if "Apple Development:" in line and "CSSMERR" not in line:
                parts = line.strip().split()
                if len(parts) >= 2:
                    dev_id = parts[1]
                    break

        if dev_id:
            dev_dir = work / "DevSignedApps"
            dev_app = dev_dir / "Key Stats.app"
            make_variant_app(base_app, dev_app, version="1.0.0", bundle_id=test_bid, sign_id=dev_id)
            dev_updates = work / "dev-updates"
            with mock.lock:
                mock.etag = '"etag-dev-vs-adhoc"'
                mock.release_json = build_release_payload(
                    port, tag="v1.2.0", asset_name="KeyStats-1.2.0-arm64.zip",
                    asset_size=v120_zip.stat().st_size,
                    download_path="/download/v1.2.0/KeyStats-1.2.0-arm64.zip",
                    api_digest=v120_sha,
                )
            r_dev = run(
                [str(dev_app / "Contents/Helpers/KeyStatsUpdater"), "--background-check", "--force", "--app", str(dev_app)],
                env=make_env({"KEYSTATS_UPDATE_DIR": str(dev_updates)}),
                check=False,
            )
            assert r_dev.returncode == 0, f"Apple Dev -> ad-hoc must not silent-install (rc=0), got {r_dev.returncode}: {r_dev.stderr}"
            dev_state = json.loads((dev_updates / "state.json").read_text())
            assert dev_state.get("signingCompatibility") == "requiresConfirmation", dev_state

            # Now sign v1.2.0 with the SAME Apple Development identity -> must be compatible!
            dev_v120 = releases_dir / "v1.2.0-dev/Key Stats.app"
            make_variant_app(base_app, dev_v120, version="1.2.0", bundle_id=test_bid, sign_id=dev_id)
            dev_v120_zip = releases_dir / "KeyStats-1.2.0-dev-arm64.zip"
            dev_v120_sha = zip_app(dev_v120, dev_v120_zip)
            with mock.lock:
                mock.etag = '"etag-dev-same-team"'
                mock.files["/cdn/dev-120.zip"] = dev_v120_zip.read_bytes()
                mock.release_json = build_release_payload(
                    port, tag="v1.2.0", asset_name="KeyStats-1.2.0-dev-arm64.zip",
                    asset_size=dev_v120_zip.stat().st_size,
                    download_path="/cdn/dev-120.zip",
                    api_digest=dev_v120_sha,
                )
            dev_updates2 = work / "dev-updates-same"
            r_same = run(
                [str(dev_app / "Contents/Helpers/KeyStatsUpdater"), "--background-check", "--force", "--dashboard-open", "--app", str(dev_app)],
                env=make_env({"KEYSTATS_UPDATE_DIR": str(dev_updates2)}),
                check=False,
            )
            assert r_same.returncode == 0, r_same.stderr
            dev_state2 = json.loads((dev_updates2 / "state.json").read_text())
            assert dev_state2.get("signingCompatibility") == "compatible", dev_state2
            print("PASS [7/9]. Real codesign verification: Apple Dev -> ad-hoc requires confirmation; same-team Apple Dev is compatible.")
        elif isolated:
            print("SKIP [7/9]. Isolated run does not access the signing keychain.")
        else:
            print("SKIP [7/9]. No valid local Apple Development signing identity.")

        # Scenario 8: Interactive --dashboard-open staging, tampered staged zip re-download, & backup pruning
        # ------------------------------------------------------------------
        dash_dir = work / "DashboardOpenApps"
        dash_app = dash_dir / "Key Stats.app"
        make_variant_app(base_app, dash_app, version="1.0.0", bundle_id=test_bid, sign_id="-")
        dash_updates = work / "dash-updates"
        dash_backups = work / "dash-backups"
        dash_backups.mkdir(parents=True)
        # Seed 7 dummy old backups to verify pruning keeps 5 most recent on apply.
        for i in range(7):
            p = dash_backups / f"KeyStats-0.9.{i}-2026010{i}-000000.zip"
            p.write_bytes(b"old")
            t = time.time() - (100 - i)
            os.utime(p, (t, t))

        with mock.lock:
            mock.etag = '"etag-dash-open"'
            mock.release_json = build_release_payload(
                port,
                tag="v1.2.0",
                asset_name="KeyStats-1.2.0-arm64.zip",
                asset_size=v120_zip.stat().st_size,
                download_path="/download/v1.2.0/KeyStats-1.2.0-arm64.zip",
                api_digest=v120_sha,
                checksum_path="/download/v1.2.0/SHA256SUMS.txt",
                checksum_size=len(sums_bytes),
            )

        r_dash = run(
            [str(dash_app / "Contents/Helpers/KeyStatsUpdater"), "--background-check", "--force", "--dashboard-open", "--app", str(dash_app)],
            env=make_env({"KEYSTATS_UPDATE_DIR": str(dash_updates), "KEYSTATS_BACKUP_DIR": str(dash_backups)}),
            check=False,
        )
        assert r_dash.returncode == 0, f"--dashboard-open must stage without quitting (rc=0), got {r_dash.returncode}: {r_dash.stderr}"
        dash_state = json.loads((dash_updates / "state.json").read_text())
        assert dash_state.get("stagedVersion") == "1.2.0" and dash_state.get("signingCompatibility") == "compatible", dash_state
        staged_zip = Path(dash_state["stagedZipPath"])
        assert staged_zip.exists()

        # Tamper with cached staged zip on disk -> next check must detect hash mismatch and re-download cleanly!
        old_stage_bundle = dash_state["stagedBundlePath"]
        staged_zip.write_bytes(b"corrupted-local-cache")
        r_redl = run(
            [str(dash_app / "Contents/Helpers/KeyStatsUpdater"), "--background-check", "--force", "--dashboard-open", "--app", str(dash_app)],
            env=make_env({"KEYSTATS_UPDATE_DIR": str(dash_updates), "KEYSTATS_BACKUP_DIR": str(dash_backups)}),
            check=False,
        )
        assert r_redl.returncode == 0, r_redl.stderr
        dash_state2 = json.loads((dash_updates / "state.json").read_text())
        assert dash_state2["stagedBundlePath"] != old_stage_bundle, "Corrupted cached zip must trigger fresh re-download"
        assert sha256_file(Path(dash_state2["stagedZipPath"])) == v120_sha

        # Now apply staged update interactively (no daemon running) and verify backup pruning keeps at most 5!
        tracked_apps.append(dash_app)
        plan_dash = dash_updates / "interactive-plan.json"
        plan_dash.write_text(json.dumps({
            "targetAppPath": str(dash_app),
            "stagedAppPath": dash_state2["stagedBundlePath"],
            "expectedVersion": "1.2.0",
            "previousVersion": "1.0.0",
            "targetBundleID": test_bid,
            "expectedDaemonPID": None,
            "relaunchBackground": True,
            "allowConfirmationSigning": False,
            "updatesDirPath": str(dash_updates),
            "backupsDirPath": str(dash_backups),
            "stagingRootToClean": str(Path(dash_state2["stagedBundlePath"]).parents[1]),
            "relaunchArgs": None,
        }))
        run(
            [str(base_app / "Contents/Helpers/KeyStatsUpdater"), "--apply", str(plan_dash)],
            env=make_env({"KEYSTATS_UPDATE_DIR": str(dash_updates), "KEYSTATS_BACKUP_DIR": str(dash_backups)}),
        )
        assert plist_version(dash_app) == "1.2.0"
        remaining_backups = list(dash_backups.glob("KeyStats-*.zip"))
        assert len(remaining_backups) == 5, f"Expected backup pruning to keep 5 zips, found {len(remaining_backups)}"
        assert any(p.name.startswith("KeyStats-1.0.0-") for p in remaining_backups)
        kill_app_processes(dash_app)
        print("PASS [8/9]. Dashboard-open staging, corrupted cache re-download, interactive apply and backup pruning (5 max).")

        # ------------------------------------------------------------------
        # Scenario 9: Live GitHub Releases API connectivity check
        # ------------------------------------------------------------------
        if isolated:
            print("SKIP [9/9]. Isolated run uses loopback HTTP only.")
            print("PASS. All isolated updater scenarios.")
            return
        live_updates = work / "live-github"
        live_env = dict(os.environ, KEYSTATS_UPDATE_DIR=str(live_updates))
        live_env.pop("KEYSTATS_UPDATE_API_URL", None)
        live_env.pop("KEYSTATS_UPDATE_REPO", None)
        r_live = run(
            [str(base_app / "Contents/Helpers/KeyStatsUpdater"), "--check", "--force", "--app", str(base_app)],
            env=live_env,
            check=False,
        )
        assert r_live.returncode == 0 and any(
            k in r_live.stdout for k in ("NO_RELEASES", "UP_TO_DATE", "UPDATE_AVAILABLE")
        ), f"Live GitHub API check failed: rc={r_live.returncode} out={r_live.stdout} err={r_live.stderr}"
        # The same check from a build with Edge Controls must ask the private
        # channel, and say so when this Mac has no sign-in for it.
        live_edge = work / "LiveEdge/Key Stats.app"
        make_variant_app(base_app, live_edge, version="0.0.1", bundle_id=test_bid, edge_controls=True)
        edge_live = work / "live-edge"
        r_edge = run([str(base_app / "Contents/Helpers/KeyStatsUpdater"), "--check", "--force", "--app", str(live_edge)],
                     env=dict(live_env, KEYSTATS_UPDATE_DIR=str(edge_live)), check=False)
        edge_source = json.loads((edge_live / "state.json").read_text())["source"]
        assert "/ply-edge/releases?" in edge_source, edge_source
        assert ("UPDATE_AVAILABLE" in r_edge.stdout and "tag=key-stats-v" in r_edge.stdout) or "gh auth login" in r_edge.stderr, r_edge
        print(f"PASS. Live Edge Controls channel ({(r_edge.stdout or r_edge.stderr).strip()[:80]}).")
        print(f"PASS [9/9]. Live GitHub API check succeeded ({r_live.stdout.strip()}).")
        print("PASS. All 9 updater scenarios." if dev_id else "PASS. 8 updater scenarios, signing comparison skipped.")

    finally:
        for app in tracked_apps:
            kill_app_processes(app)
        if server is not None:
            server.shutdown()
            server.server_close()
        if work.is_dir() and not work.is_symlink():
            shutil.rmtree(work)


if __name__ == "__main__":
    main()
