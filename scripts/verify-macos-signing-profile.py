#!/usr/bin/env python3
"""Fail closed when a macOS provisioning profile does not authorize a signed build.

macOS (AMFI) kills a Developer ID app at launch when it claims a restricted entitlement
its embedded provisioning profile does not grant, even though codesign, notarization and
Gatekeeper all accept it (v1.11.0 shipped that way). release.yml runs this before building.

Usage: verify-macos-signing-profile.py PROFILE ENTITLEMENTS [--cert-sha1 SHA1]

PROFILE is a CMS-signed .provisionprofile or an already decoded plist. Errors name keys,
never values: entitlement values and certificates carry the team ID, and this repo is public.
Stdlib only; runs under stock macOS /usr/bin/python3 (3.9) and /usr/bin/openssl (LibreSSL).
"""

import argparse
import datetime
import hashlib
import plistlib
import re
import subprocess
import sys


def load_profile(path):
    with open(path, "rb") as f:
        data = f.read()
    try:
        return plistlib.loads(data)
    except Exception:
        pass
    # `security cms -D` needs a writable default keychain, which CI and sandboxes lack.
    result = subprocess.run(
        ["/usr/bin/openssl", "smime", "-inform", "der", "-verify", "-noverify", "-in", path],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    if result.returncode != 0 or not result.stdout:
        raise ValueError("not a plist or a CMS-signed provisioning profile")
    return plistlib.loads(result.stdout)


def _string_authorized(requested, allowed):
    # Apple TN3125: "*" allows anything, "<prefix>*" allows values with that prefix.
    if allowed.endswith("*"):
        return requested.startswith(allowed[:-1])
    return requested == allowed


def _strings_authorized(requested, allowed):
    """Every requested string matches at least one allowed string."""
    if not isinstance(requested, list):
        requested = [requested]
    return all(
        isinstance(r, str) and any(_string_authorized(r, a) for a in allowed) for r in requested
    )


def authorized(requested, allowed):
    if isinstance(allowed, str):
        allowed = [allowed]
    if isinstance(allowed, list) and all(isinstance(a, str) for a in allowed):
        if isinstance(requested, (str, list)):
            return _strings_authorized(requested, allowed)
        return False
    return type(requested) is type(allowed) and requested == allowed


def check(profile, entitlements, cert_sha1=None, now=None):
    """Return a list of violations; empty means the profile authorizes the build."""
    if not isinstance(profile, dict):
        return ["provisioning profile is not a dictionary plist"]
    if not isinstance(entitlements, dict):
        return ["entitlements file is not a dictionary plist"]
    errors = []

    granted = profile.get("Entitlements")
    if not isinstance(granted, dict):
        errors.append("provisioning profile has no Entitlements dictionary")
        granted = {}
    for key in sorted(entitlements):
        if key not in granted:
            errors.append("entitlement %s is not in the provisioning profile" % key)
        elif not authorized(entitlements[key], granted[key]):
            errors.append("entitlement %s has a value the provisioning profile does not authorize" % key)

    platform = profile.get("Platform")
    if not isinstance(platform, list) or "OSX" not in platform:
        errors.append("provisioning profile Platform does not include OSX")

    if profile.get("ProvisionsAllDevices") is not True:
        errors.append(
            "provisioning profile ProvisionsAllDevices is not true (not a Developer ID profile)"
        )

    expires = profile.get("ExpirationDate")
    if not isinstance(expires, datetime.datetime):
        errors.append("provisioning profile has no ExpirationDate")
    else:
        # plistlib returns naive datetimes in UTC.
        if expires.tzinfo is not None:
            expires = expires.astimezone(datetime.timezone.utc).replace(tzinfo=None)
        if now is None:
            now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        if expires <= now:
            errors.append("provisioning profile expired on %s UTC" % expires.date().isoformat())

    if cert_sha1 is not None:
        certs = profile.get("DeveloperCertificates")
        fingerprints = set()
        if isinstance(certs, list):
            fingerprints = {hashlib.sha1(c).hexdigest() for c in certs if isinstance(c, bytes)}
        if cert_sha1.lower() not in fingerprints:
            errors.append(
                "signing certificate is not in the provisioning profile's DeveloperCertificates"
            )

    return errors


def _sha1(value):
    if not re.fullmatch(r"[0-9A-Fa-f]{40}", value):
        raise argparse.ArgumentTypeError("expected a 40-character hex SHA-1 fingerprint")
    return value


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("profile", help=".provisionprofile (CMS) or decoded plist")
    parser.add_argument("entitlements", help="entitlements plist the app is signed with")
    parser.add_argument("--cert-sha1", type=_sha1, help="SHA-1 of the signing certificate")
    args = parser.parse_args(argv)

    try:
        profile = load_profile(args.profile)
    except Exception as e:
        print("error: cannot read provisioning profile: %s" % _reason(e), file=sys.stderr)
        return 1
    try:
        with open(args.entitlements, "rb") as f:
            entitlements = plistlib.load(f)
    except Exception as e:
        print("error: cannot read entitlements: %s" % _reason(e), file=sys.stderr)
        return 1

    errors = check(profile, entitlements, args.cert_sha1)
    if errors:
        for error in errors:
            print("error: %s" % error, file=sys.stderr)
        print(
            "error: %d problem(s); the app would be killed at launch. "
            "Fix the App ID capabilities and regenerate the profile (docs/configuration.md)."
            % len(errors),
            file=sys.stderr,
        )
        return 1
    print(
        "Provisioning profile authorizes all %d entitlements (OSX, Developer ID, not expired%s)."
        % (len(entitlements), ", signing certificate included" if args.cert_sha1 else "")
    )
    return 0


def _reason(exc):
    # Never echo file contents: OS and plist parser messages only.
    if isinstance(exc, OSError):
        return exc.strerror or type(exc).__name__
    if isinstance(exc, ValueError):
        return str(exc)
    return type(exc).__name__

if __name__ == "__main__":
    sys.exit(main())
