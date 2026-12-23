"""Tests for verify-macos-signing-profile.py. Run on macOS:
/usr/bin/python3 -m unittest scripts/test_verify_signing_profile.py -v
"""

import contextlib
import datetime
import hashlib
import importlib.util
import io
import os
import plistlib
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SCRIPT = os.path.join(HERE, "verify-macos-signing-profile.py")
ENTITLEMENTS = os.path.join(ROOT, "src-tauri", "Entitlements.plist")

spec = importlib.util.spec_from_file_location("verify_signing_profile", SCRIPT)
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)

TEAM = "ZZ9TESTTEAM"  # synthetic; must never be printed
BUNDLE_ID = "io.github.narvallabs.badger"
CERT = b"synthetic DER certificate bytes"
CERT_SHA1 = hashlib.sha1(CERT).hexdigest().upper()


def release_entitlements():
    """src-tauri/Entitlements.plist plus the keys release.yml adds from APPLE_TEAM_ID."""
    with open(ENTITLEMENTS, "rb") as f:
        ents = plistlib.load(f)
    ents["com.apple.application-identifier"] = "%s.%s" % (TEAM, BUNDLE_ID)
    ents["com.apple.developer.team-identifier"] = TEAM
    return ents


def developer_id_profile():
    """Shaped like a real Developer ID profile with iCloud and Push Notifications."""
    return {
        "Name": "Badger Developer ID",
        "Platform": ["OSX"],
        "ProvisionsAllDevices": True,
        "ExpirationDate": datetime.datetime.utcnow().replace(microsecond=0)
        + datetime.timedelta(days=365),
        "DeveloperCertificates": [b"another certificate", CERT],
        "TeamIdentifier": [TEAM],
        "Entitlements": {
            "com.apple.application-identifier": "%s.%s" % (TEAM, BUNDLE_ID),
            "com.apple.developer.team-identifier": TEAM,
            "keychain-access-groups": ["%s.*" % TEAM],
            "com.apple.developer.icloud-services": "*",
            "com.apple.developer.icloud-container-identifiers": ["iCloud.%s" % BUNDLE_ID],
            "com.apple.developer.icloud-container-environment": ["Development", "Production"],
            "com.apple.developer.ubiquity-container-identifiers": ["iCloud.%s" % BUNDLE_ID],
            "com.apple.developer.aps-environment": "production",
        },
    }


class RunCli:
    """Writes plists to a temp dir and runs main(), capturing exit code and output."""

    def invoke(self, profile, entitlements, cert_sha1=CERT_SHA1, raw_profile=None):
        with tempfile.TemporaryDirectory() as tmp:
            profile_path = os.path.join(tmp, "profile.plist")
            with open(profile_path, "wb") as f:
                f.write(raw_profile if raw_profile is not None else plistlib.dumps(profile))
            ents_path = os.path.join(tmp, "Entitlements.plist")
            with open(ents_path, "wb") as f:
                plistlib.dump(entitlements, f)
            argv = [profile_path, ents_path]
            if cert_sha1:
                argv += ["--cert-sha1", cert_sha1]
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = verify.main(argv)
            return code, out.getvalue() + err.getvalue()


class VerifySigningProfileTest(unittest.TestCase, RunCli):
    def assertFailsNaming(self, profile, entitlements, *needles, **kwargs):
        code, output = self.invoke(profile, entitlements, **kwargs)
        self.assertEqual(code, 1, output)
        for needle in needles:
            self.assertIn(needle, output)
        self.assertNotIn(TEAM, output)
        return output

    def test_valid_developer_id_profile_passes_without_printing_team_id(self):
        code, output = self.invoke(developer_id_profile(), release_entitlements())
        self.assertEqual(code, 0, output)
        self.assertIn("authorizes all 6 entitlements", output)
        self.assertNotIn(TEAM, output)

    def test_v1_11_0_profile_without_push_notifications_fails(self):
        profile = developer_id_profile()
        del profile["Entitlements"]["com.apple.developer.aps-environment"]
        output = self.assertFailsNaming(
            profile, release_entitlements(), "com.apple.developer.aps-environment"
        )
        self.assertIn("not in the provisioning profile", output)

    def test_aps_environment_development_does_not_authorize_production(self):
        profile = developer_id_profile()
        profile["Entitlements"]["com.apple.developer.aps-environment"] = "development"
        output = self.assertFailsNaming(
            profile, release_entitlements(), "com.apple.developer.aps-environment"
        )
        self.assertIn("does not authorize", output)
        self.assertNotIn("development", output)

    def test_missing_or_wrong_icloud_container_identifiers_fails(self):
        key = "com.apple.developer.icloud-container-identifiers"
        for granted in (None, ["iCloud.com.example.other"], "iCloud.com.example.other"):
            with self.subTest(granted=granted):
                profile = developer_id_profile()
                if granted is None:
                    del profile["Entitlements"][key]
                else:
                    profile["Entitlements"][key] = granted
                self.assertFailsNaming(profile, release_entitlements(), key)

    def test_missing_or_wrong_icloud_container_environment_fails(self):
        key = "com.apple.developer.icloud-container-environment"
        for granted in (None, ["Development"], "Development"):
            with self.subTest(granted=granted):
                profile = developer_id_profile()
                if granted is None:
                    del profile["Entitlements"][key]
                else:
                    profile["Entitlements"][key] = granted
                self.assertFailsNaming(profile, release_entitlements(), key)

    def test_icloud_services_wildcard_string_authorizes_requested_array(self):
        self.assertTrue(verify.authorized(["CloudKit"], "*"))
        self.assertTrue(verify.authorized(["CloudKit", "CloudDocuments"], "*"))
        self.assertTrue(verify.authorized(["CloudKit"], ["CloudKit", "CloudDocuments"]))
        self.assertFalse(verify.authorized(["CloudKit"], ["CloudDocuments"]))
        self.assertFalse(verify.authorized(["CloudKit", "CloudDocuments"], ["CloudKit"]))

    def test_prefix_wildcard(self):
        self.assertTrue(verify.authorized("%s.%s" % (TEAM, BUNDLE_ID), "%s.*" % TEAM))
        self.assertTrue(verify.authorized(["%s.shared" % TEAM], ["%s.*" % TEAM]))
        self.assertFalse(verify.authorized("OTHERTEAM.%s" % BUNDLE_ID, "%s.*" % TEAM))

        profile = developer_id_profile()
        profile["Entitlements"]["com.apple.application-identifier"] = "%s.*" % TEAM
        code, output = self.invoke(profile, release_entitlements())
        self.assertEqual(code, 0, output)

        profile["Entitlements"]["com.apple.application-identifier"] = "OTHERTEAM.*"
        self.assertFailsNaming(profile, release_entitlements(), "com.apple.application-identifier")

    def test_non_string_values_need_exact_equality(self):
        self.assertTrue(verify.authorized(True, True))
        self.assertFalse(verify.authorized(True, False))
        self.assertFalse(verify.authorized(1, True))
        self.assertFalse(verify.authorized(True, "*"))
        self.assertFalse(verify.authorized(True, ["*"]))
        profile = developer_id_profile()
        profile["Entitlements"]["com.apple.security.app-sandbox"] = False
        ents = release_entitlements()
        ents["com.apple.security.app-sandbox"] = True
        self.assertFailsNaming(profile, ents, "com.apple.security.app-sandbox")

    def test_signing_certificate_not_in_profile_fails(self):
        self.assertFailsNaming(
            developer_id_profile(),
            release_entitlements(),
            "signing certificate",
            cert_sha1="0" * 40,
        )

    def test_cert_sha1_match_is_case_insensitive(self):
        code, output = self.invoke(
            developer_id_profile(), release_entitlements(), cert_sha1=CERT_SHA1.lower()
        )
        self.assertEqual(code, 0, output)

    def test_expired_profile_fails(self):
        profile = developer_id_profile()
        profile["ExpirationDate"] = datetime.datetime.utcnow() - datetime.timedelta(minutes=1)
        self.assertFailsNaming(profile, release_entitlements(), "expired")

    def test_expiry_compares_in_utc(self):
        expires = datetime.datetime(2030, 1, 1, 12, 0)
        profile = developer_id_profile()
        profile["ExpirationDate"] = expires
        ents = release_entitlements()
        self.assertEqual(
            verify.check(profile, ents, now=expires - datetime.timedelta(seconds=1)), []
        )
        self.assertTrue(verify.check(profile, ents, now=expires))
        aware = expires.replace(tzinfo=datetime.timezone(datetime.timedelta(hours=2)))
        profile["ExpirationDate"] = aware  # 10:00 UTC
        self.assertTrue(verify.check(profile, ents, now=datetime.datetime(2030, 1, 1, 11, 0)))

    def test_development_profile_fails(self):
        profile = developer_id_profile()
        profile["ProvisionsAllDevices"] = False
        self.assertFailsNaming(profile, release_entitlements(), "ProvisionsAllDevices")
        del profile["ProvisionsAllDevices"]
        self.assertFailsNaming(profile, release_entitlements(), "ProvisionsAllDevices")

    def test_non_macos_profile_fails(self):
        profile = developer_id_profile()
        profile["Platform"] = ["iOS", "xrOS", "visionOS"]
        self.assertFailsNaming(profile, release_entitlements(), "Platform")

    def test_reports_every_violation(self):
        profile = developer_id_profile()
        del profile["Entitlements"]["com.apple.developer.aps-environment"]
        profile["Platform"] = ["iOS"]
        profile["ProvisionsAllDevices"] = False
        output = self.assertFailsNaming(
            profile,
            release_entitlements(),
            "aps-environment",
            "Platform",
            "ProvisionsAllDevices",
            "signing certificate",
            "4 problem(s)",
            cert_sha1="0" * 40,
        )
        self.assertEqual(output.count("error:"), 5)

    def test_corrupt_profile_fails_cleanly(self):
        for raw in (b"", b"not a profile \x00\x01\x02", b"<?xml version='1.0'?><plist><dict>"):
            with self.subTest(raw=raw):
                self.assertFailsNaming(
                    None, release_entitlements(), "cannot read provisioning profile", raw_profile=raw
                )

    def test_non_dict_profile_and_missing_entitlements_fail_cleanly(self):
        self.assertFailsNaming(["not", "a", "dict"], release_entitlements(), "not a dictionary")
        profile = developer_id_profile()
        del profile["Entitlements"]
        self.assertFailsNaming(profile, release_entitlements(), "no Entitlements dictionary")

    def test_missing_entitlements_file_fails_cleanly(self):
        with tempfile.TemporaryDirectory() as tmp:
            profile_path = os.path.join(tmp, "profile.plist")
            with open(profile_path, "wb") as f:
                plistlib.dump(developer_id_profile(), f)
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                code = verify.main([profile_path, os.path.join(tmp, "missing.plist")])
            self.assertEqual(code, 1)
            self.assertIn("cannot read entitlements", err.getvalue())


class CmsProvisioningProfileTest(unittest.TestCase):
    """The real CI path: a CMS-signed .provisionprofile decoded with /usr/bin/openssl."""

    def test_cms_signed_profile_end_to_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            key, cert = os.path.join(tmp, "key.pem"), os.path.join(tmp, "cert.pem")
            subprocess.run(
                ["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                 "-keyout", key, "-out", cert, "-days", "1", "-subj", "/CN=Badger test signer"],
                check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )

            def sign(profile_dict, name):
                plist = os.path.join(tmp, name + ".plist")
                with open(plist, "wb") as f:
                    plistlib.dump(profile_dict, f)
                signed = os.path.join(tmp, name + ".provisionprofile")
                subprocess.run(
                    ["/usr/bin/openssl", "smime", "-sign", "-binary", "-nodetach",
                     "-outform", "der", "-in", plist, "-signer", cert, "-inkey", key,
                     "-out", signed],
                    check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                )
                with open(signed, "rb") as f:
                    self.assertFalse(f.read().lstrip().startswith(b"<?xml"))
                return signed

            ents = os.path.join(tmp, "Entitlements.plist")
            with open(ents, "wb") as f:
                plistlib.dump(release_entitlements(), f)

            good = sign(developer_id_profile(), "good")
            self.assertEqual(verify.load_profile(good)["Entitlements"]["com.apple.developer.aps-environment"], "production")
            result = subprocess.run(
                ["/usr/bin/python3", SCRIPT, good, ents, "--cert-sha1", CERT_SHA1],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn(TEAM, result.stdout + result.stderr)

            missing_push = developer_id_profile()
            del missing_push["Entitlements"]["com.apple.developer.aps-environment"]
            bad = sign(missing_push, "bad")
            result = subprocess.run(
                ["/usr/bin/python3", SCRIPT, bad, ents, "--cert-sha1", CERT_SHA1],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True,
            )
            self.assertEqual(result.returncode, 1)
            self.assertIn("com.apple.developer.aps-environment", result.stderr)
            self.assertNotIn(TEAM, result.stdout + result.stderr)

    def test_invalid_cert_sha1_argument_is_rejected(self):
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as ctx:
                verify.main(["p", "e", "--cert-sha1", "not-a-sha1"])
        self.assertEqual(ctx.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
