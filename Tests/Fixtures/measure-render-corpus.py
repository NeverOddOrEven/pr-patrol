#!/usr/bin/env python3
"""What GitHub's renderer loads for each input of render-corpus.json.

    python3 -I Tests/Fixtures/measure-render-corpus.py            # reports where GitHub now differs
    python3 -I Tests/Fixtures/measure-render-corpus.py --write    # records what GitHub says today

Each input goes to GitHub's `POST /markdown` through `gh`, so keep to made-up domains.
"""

import datetime
import json
import pathlib
import subprocess
import sys
from html.parser import HTMLParser
from urllib.parse import urlsplit

CORPUS = pathlib.Path(__file__).with_name("render-corpus.json")
# What a tag fetches by being shown. A camo address names the one it stands for in `data-canonical-src`.
LOADING = {"img", "source", "video", "audio", "track", "embed", "object", "iframe", "input", "image"}
ADDRESSES = ("src", "srcset", "poster", "data")


class Loads(HTMLParser):
    def __init__(self):
        super().__init__()
        self.found = []

    def handle_starttag(self, tag, attrs):
        if tag not in LOADING:
            return
        attrs = dict(attrs)
        canonical = attrs.get("data-canonical-src")
        addresses = [canonical] if canonical else [attrs.get(name) for name in ADDRESSES]
        for address in filter(None, addresses):
            name = urlsplit(address).hostname or address
            if name not in self.found:
                self.found.append(name)


def rendered(markdown):
    request = json.dumps({"text": markdown, "mode": "gfm"})
    return subprocess.run(
        ["gh", "api", "markdown", "--input", "-"], input=request, capture_output=True, text=True, check=True
    ).stdout


def main():
    write = "--write" in sys.argv[1:]
    corpus = json.loads(CORPUS.read_text())
    changed = 0
    for case in corpus["cases"]:
        parser = Loads()
        parser.feed(rendered(case["markdown"]))
        parser.close()
        if case.get("github") != parser.found:
            changed += 1
            print(f"{case['name']}: recorded {case.get('github')}, GitHub now loads {parser.found}")
            case["github"] = parser.found
    print(f"{len(corpus['cases'])} inputs, {changed} differ")
    if write:
        corpus["measured"] = datetime.date.today().isoformat()
        CORPUS.write_text(json.dumps(corpus, indent=2, ensure_ascii=False) + "\n")
    elif changed:
        sys.exit(1)


if __name__ == "__main__":
    main()
