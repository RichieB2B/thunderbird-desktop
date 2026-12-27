# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at http://mozilla.org/MPL/2.0/.

"""Rewrite CFBundleVersion in a macOS Info.plist.

Portable replacement for `plutil -replace` in the build recipe: TB mac CI
builds run on Linux workers, where plutil does not exist.
"""

import argparse
import plistlib


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True, help="CFBundleVersion value")
    parser.add_argument("plist", help="path to the Info.plist to update")
    args = parser.parse_args()

    with open(args.plist, "rb") as fh:
        plist = plistlib.load(fh)

    plist["CFBundleVersion"] = args.version

    with open(args.plist, "wb") as fh:
        plistlib.dump(plist, fh, fmt=plistlib.FMT_XML)


if __name__ == "__main__":
    main()
