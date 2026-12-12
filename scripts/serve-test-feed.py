#!/usr/bin/env python3
"""Serve a built release to Obadh Updater from this Mac, to rehearse an update
before it is published.

It answers the two requests the updater makes, laid out as GitHub lays them out:

    GET /releases/latest                      the release, as GitHub's API describes one
    GET /releases/download/<tag>/Obadh.pkg    the package

and nothing else. It listens on 127.0.0.1 only, publishes nothing, and changes
nothing. The updater is pointed at it by a root-owned preference; docs/releasing.md
has the whole rehearsal.

    ./scripts/serve-test-feed.py                      serve dist/Obadh.pkg on port 8765
    ./scripts/serve-test-feed.py --notes docs/release-notes/1.2.md
    ./scripts/serve-test-feed.py --print              print the release JSON and exit
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSET = "Obadh.pkg"
# PackageVerifier.sizeLimit in the updaters that shipped in 1.1 and 1.2, which
# are the ones a rehearsal updates from. They refuse a larger package before
# downloading it.
SIZE_LIMIT = 64 << 20


def package_version(path):
    """The version the package itself declares, which is what the updater checks
    the release's tag against."""
    with tempfile.TemporaryDirectory() as work:
        expanded = os.path.join(work, "expanded")
        subprocess.run(["/usr/sbin/pkgutil", "--expand", path, expanded], check=True,
                       stdout=subprocess.DEVNULL)
        return ElementTree.parse(os.path.join(expanded, "PackageInfo")).getroot().get("version")


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def release(base, version, size, digest, notes):
    tag = "v" + version
    return {
        "tag_name": tag,
        "draft": False,
        "prerelease": False,
        "html_url": "%s/releases/tag/%s" % (base, tag),
        "body": notes,
        "assets": [{
            "name": ASSET,
            "size": size,
            "state": "uploaded",
            "digest": "sha256:" + digest,
            "browser_download_url": "%s/releases/download/%s/%s" % (base, tag, ASSET),
        }],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--pkg", default=os.path.join(ROOT, "dist", ASSET))
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--notes", help="a Markdown file to serve as the release notes")
    parser.add_argument("--version", help="the release's version; read from the package when omitted")
    parser.add_argument("--print", action="store_true", dest="print_only",
                        help="print the release JSON and exit")
    arguments = parser.parse_args()

    if not os.path.isfile(arguments.pkg):
        sys.exit("error: no package at %s. Run ./scripts/package.sh first." % arguments.pkg)
    size = os.path.getsize(arguments.pkg)
    if size > SIZE_LIMIT:
        sys.exit("error: the package is %d bytes. The updaters in 1.1 and 1.2 refuse anything over %d."
                 % (size, SIZE_LIMIT))
    version = arguments.version or package_version(arguments.pkg)
    notes = ""
    if arguments.notes:
        with open(arguments.notes, encoding="utf-8") as handle:
            notes = handle.read()
    base = "http://127.0.0.1:%d" % arguments.port
    body = json.dumps(release(base, version, size, sha256(arguments.pkg), notes),
                      ensure_ascii=False, indent=2).encode("utf-8")
    if arguments.print_only:
        sys.stdout.buffer.write(body + b"\n")
        return

    package_path = "/releases/download/v%s/%s" % (version, ASSET)

    class Feed(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == "/releases/latest":
                self.send_response(200)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            elif self.path == package_path:
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(size))
                self.end_headers()
                with open(arguments.pkg, "rb") as handle:
                    for chunk in iter(lambda: handle.read(1 << 20), b""):
                        self.wfile.write(chunk)
            else:
                self.send_error(404)

    server = HTTPServer(("127.0.0.1", arguments.port), Feed)
    print("Serving Obadh %s (%d bytes) at %s. Control-C stops it." % (version, size, base))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
