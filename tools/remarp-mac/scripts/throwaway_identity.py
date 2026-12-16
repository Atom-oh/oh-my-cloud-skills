"""Throwaway self-signed code-signing identities for the personal-channel tests only.

The certificates live in a temporary keychain that is deleted, and dropped from the search list,
when the block ends. Everything signed inside the block is then verified the way a user's Mac
sees it: no keychain holds the certificate and nothing trusts it. Never use this for a release.
"""
from contextlib import contextmanager
import hashlib
from pathlib import Path
import secrets
import subprocess

OPENSSL = "/usr/bin/openssl"
# Fresh for every run: it guards only the temporary keychain and PKCS#12 files below.
PASSPHRASE = secrets.token_hex(16)


def run(*args, **kwargs):
    """Like subprocess.run(check=True), but a failure shows the tool's own error."""
    result = subprocess.run([*map(str, args)], capture_output=True, **kwargs)
    if result.returncode:
        error = result.stderr if isinstance(result.stderr, str) else result.stderr.decode(errors="replace")
        raise AssertionError(f"{' '.join(map(str, args))} failed: {error}")
    return result


def make_certificate(folder, name):
    """A self-signed code-signing certificate; returns (PKCS#12 path, upper-case SHA-1)."""
    folder = Path(folder)
    folder.mkdir()
    (folder / "cert.cnf").write_text(
        "[req]\ndistinguished_name = dn\nx509_extensions = ext\nprompt = no\n"
        f"[dn]\nCN = {name}\n"
        "[ext]\nbasicConstraints = critical, CA:FALSE\nkeyUsage = critical, digitalSignature\n"
        "extendedKeyUsage = critical, codeSigning\nsubjectKeyIdentifier = hash\n")
    run(OPENSSL, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
        "-config", folder / "cert.cnf", "-keyout", folder / "key.pem", "-out", folder / "cert.pem")
    run(OPENSSL, "pkcs12", "-export", "-inkey", folder / "key.pem", "-in", folder / "cert.pem",
        "-name", name, "-out", folder / "id.p12", "-passout", f"pass:{PASSPHRASE}")
    der = run(OPENSSL, "x509", "-in", folder / "cert.pem", "-outform", "der").stdout
    (folder / "key.pem").unlink()
    return folder / "id.p12", hashlib.sha1(der).hexdigest().upper()


def security(*args):
    return run("security", *args, text=True)


@contextmanager
def keychain(folder, *names):
    """Yields (keychain path, {name: SHA-1}); the keychain is gone afterwards.

    No trust setting is added, on purpose: users' Macs have none either. codesign signs with an
    identity that find-identity lists as CSSMERR_TP_NOT_TRUSTED, and the pinned-leaf requirement
    verifies without it; the macOS jobs (test_install_personal.py, update-check.py) show both
    on every run.
    """
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    pins = {}
    p12s = []
    for index, name in enumerate(names):
        p12, pins[name] = make_certificate(folder / f"cert-{index}", name)
        p12s.append(p12)
    path = folder / "throwaway.keychain-db"
    listed = security("list-keychains", "-d", "user").stdout
    searched = [line.strip().strip('"') for line in listed.splitlines() if line.strip()]
    security("create-keychain", "-p", PASSPHRASE, path)
    try:
        security("set-keychain-settings", path)
        security("unlock-keychain", "-p", PASSPHRASE, path)
        for p12 in p12s:
            security("import", p12, "-k", path, "-P", PASSPHRASE, "-T", "/usr/bin/codesign")
        security("set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", PASSPHRASE, path)
        security("list-keychains", "-d", "user", "-s", path, *searched)
        print(security("find-identity", "-p", "codesigning", path).stdout, flush=True)
        yield path, pins
    finally:
        security("list-keychains", "-d", "user", "-s", *searched)
        security("delete-keychain", path)
        for p12 in p12s:
            p12.unlink(missing_ok=True)
    assert not path.exists()
