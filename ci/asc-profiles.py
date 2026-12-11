#!/usr/bin/env python3
"""App Store provisioning profiles for the app and its widget extension, made through the App Store
Connect API at build time (no Xcode, no portal clicks).
Usage: python3 -I ci/asc-profiles.py OUT_DIR BUNDLE_ID [BUNDLE_ID ...]
Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_API_KEY_P8 (secrets; never printed). Public repo: print ids only.
Optional env: ASC_REQUIRE_GROUP=<app group id> -> exit 1 unless every profile carries that group;
ASC_PROFILE_PREFIX (default "TinyFlips CI") -> profile names "<prefix> <bundle id>" (the stored fallback
profiles use another prefix so CI runs never delete them).

Network errors, HTTP 429 and 5xx are retried with backoff (GET/DELETE per call, and each bundle id's
register + profile step as a whole, which is safe to repeat: it deletes a same-named profile first).
Build 11 (2026-12-11) lost its App Group because one read timeout here sent CI to stale stored profiles.

For each bundle id: registers it if missing (iOS), turns on the App Groups capability, and creates a
fresh IOS_APP_STORE profile named "TinyFlips CI <bundle id>" (an older one of that name is deleted
first) with every distribution certificate of the team. Writes OUT_DIR/<bundle id>.mobileprovision.

Limit: the API can enable the App Groups capability but cannot create the group or assign
group.com.yaropvlv.tinyflips to an App ID; that is one click per App ID in the developer portal
(Identifiers -> the App ID -> App Groups -> Configure). Until then the profiles carry no group and
archive-upload.sh signs without the group entitlement (widgets fall back to the classic face)."""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

API = "https://api.appstoreconnect.apple.com/v1/"


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(der: bytes) -> bytes:
    """ECDSA DER signature (openssl) -> r||s, 32 bytes each (JWS ES256)."""
    assert der[0] == 0x30
    i = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert der[i] == 0x02
        n = der[i + 1]
        v = der[i + 2:i + 2 + n].lstrip(b"\x00")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def token() -> str:
    kid, iss, p8 = os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"], os.environ["ASC_API_KEY_P8"]
    now = int(time.time())
    head = b64url(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode())
    body = b64url(json.dumps({"iss": iss, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}).encode())
    msg = f"{head}.{body}".encode()
    with tempfile.TemporaryDirectory() as tmp:
        key = os.path.join(tmp, "k.p8")
        fd = os.open(key, os.O_WRONLY | os.O_CREAT, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(p8 if p8.endswith("\n") else p8 + "\n")
        der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key], input=msg, capture_output=True, check=True).stdout
    return f"{head}.{body}.{b64url(der_to_raw(der))}"


TOKEN = None
TRIES = 5          # attempts per GET/DELETE call and per bundle id step
BACKOFF = 5        # seconds, doubled each retry: 5, 10, 20, 40


class Transient(RuntimeError):
    """Network error, timeout, HTTP 429 or 5xx: worth another try."""


class ApiError(RuntimeError):
    def __init__(self, msg, code):
        super().__init__(msg)
        self.code = code


def call_once(method, path, body=None):
    req = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body else None)
    req.add_header("Authorization", "Bearer " + TOKEN)
    req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        try:
            errs = [x.get("detail") or x.get("title") for x in json.loads(detail).get("errors", [])]
        except ValueError:
            errs = [detail[:200]]
        msg = f"{method} {path.split('?')[0]} -> HTTP {e.code}: {'; '.join(map(str, errs))[:400]}"
        if e.code == 429 or e.code >= 500:
            raise Transient(msg)
        raise ApiError(msg, e.code)
    except (urllib.error.URLError, TimeoutError, ConnectionError, OSError) as e:
        raise Transient(f"{method} {path.split('?')[0]} -> {type(e).__name__}: {e}"[:300])


def retry(what, fn, *args):
    for n in range(1, TRIES + 1):
        try:
            return fn(*args)
        except Transient as e:
            if n == TRIES:
                raise RuntimeError(f"{what}: gave up after {TRIES} tries ({e})")
            wait = BACKOFF * 2 ** (n - 1)
            print(f"  {what}: {e}; retry {n}/{TRIES - 1} in {wait}s", flush=True)
            time.sleep(wait)


def call(method, path, body=None):
    # POST is not repeated here (it may have gone through); the caller repeats its whole step instead
    if method in ("GET", "DELETE"):
        return retry(f"{method} {path.split('?')[0]}", call_once, method, path, body)
    return call_once(method, path, body)


def bundle_id(identifier):
    found = call("GET", f"bundleIds?filter[identifier]={identifier}&limit=20")["data"]
    for b in found:
        if b["attributes"]["identifier"] == identifier:
            return b["id"]
    name = "Tiny Flips Widgets" if identifier.endswith(".widgets") else "Tiny Flips"
    made = call("POST", "bundleIds", {"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": name, "platform": "IOS"}}})
    print(f"registered bundle id {identifier}")
    return made["data"]["id"]


def app_groups_on(bid):
    caps = call("GET", f"bundleIds/{bid}/bundleIdCapabilities")["data"]
    if any(c["attributes"].get("capabilityType") == "APP_GROUPS" for c in caps):
        return
    try:
        call("POST", "bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities",
             "attributes": {"capabilityType": "APP_GROUPS"},
             "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}}}}})
        print("  App Groups capability enabled")
    except RuntimeError as e:
        print(f"  App Groups capability not enabled ({e})")


def certificates():
    ids = []
    for kind in ("DISTRIBUTION", "IOS_DISTRIBUTION"):
        ids += [c["id"] for c in call("GET", f"certificates?filter[certificateType]={kind}&limit=50")["data"]]
    if not ids:
        raise RuntimeError("no distribution certificate in the team")
    return ids


def profile(identifier, bid, certs, out_dir):
    name = f"{os.environ.get('ASC_PROFILE_PREFIX') or 'TinyFlips CI'} {identifier}"
    for p in call("GET", f"profiles?filter[name]={urllib.request.quote(name)}&limit=20")["data"]:
        try:
            call("DELETE", f"profiles/{p['id']}")
        except ApiError as e:
            if e.code != 404:  # already gone after a repeated step
                raise
    made = call("POST", "profiles", {"data": {"type": "profiles",
        "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}},
                          "certificates": {"data": [{"type": "certificates", "id": c} for c in certs]}}}})
    content = base64.b64decode(made["data"]["attributes"]["profileContent"])
    group = os.environ.get("ASC_REQUIRE_GROUP", "")
    if group:
        # the profile is a signed plist; an assigned group shows up as plain text in its Entitlements
        has = content.count(group.encode())
        print(f"  app group {group} in profile: {'yes' if has else 'NO'}")
        if not has:
            raise RuntimeError(f"profile for {identifier} has no App Group {group} (portal: App ID -> App Groups)")
    path = os.path.join(out_dir, identifier + ".mobileprovision")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(content)
    print(f"  profile '{name}' written")


def main():
    global TOKEN
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    out_dir, ids = sys.argv[1], sys.argv[2:]
    os.makedirs(out_dir, exist_ok=True)
    TOKEN = token()
    certs = certificates()

    def step(identifier):
        global TOKEN
        TOKEN = token()  # fresh 15 min token for each try
        bid = bundle_id(identifier)
        app_groups_on(bid)
        profile(identifier, bid, certs, out_dir)

    for identifier in ids:
        print(identifier, flush=True)
        retry(identifier, step, identifier)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, KeyError, OSError, ValueError, subprocess.CalledProcessError) as e:
        print(f"asc-profiles: {e}", file=sys.stderr)
        sys.exit(1)
