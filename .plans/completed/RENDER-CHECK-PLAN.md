# PR Patrol — Render check

Status: **built 2026-12-12: Phases 1–4, 1,053 tests in 174 suites passing, fast-forwarded into `main` locally, not
pushed.** The owner confirmed the three decisions below the same day. Written against `f781ad3` on `main` (1,032 tests
in 172 suites). Not covered: no corpus input was compared with a comment actually posted (only `POST /markdown`), and
the new warnings haven't been looked at in the running app.

**Follow-up 2026-12-13**, at the owner's request, 1,071 tests in 175 suites passing: the safeguards now ask the same
parser what is code, so a tag or an HTML comment in a code block or between backticks is posted as written, and `<image>` is treated as
`<img>`. This takes up the first item under Not in this plan.

## Goal

Before a comment is posted, read it with GitHub's own Markdown parser, locally, and stop it if it would load an image
from outside `review.imageDomains`. This closes the shapes the safeguards miss because they take a stretch for code
that GitHub reads as prose. No request is made to GitHub.

## What was measured (2026-12-12)

A probe built on `swift-cmark` (branch `gfm`, revision `4376116`) and GitHub's `POST /markdown` agreed on 9 of 9
inputs: the five open shapes and a `<picture>` with a `<source>` load in both, three controls load in neither. Made-up
domains only. These were raw inputs, not the safeguards' output.

## Found in Phase 1 (2026-12-12)

64 inputs in `Tests/Fixtures/render-corpus.json`, measured with `measure-render-corpus.py`. Two change the design below:

- **`<image src>` loads**, since an HTML parser reads it as `<img>`. It joins the loading tags. The safeguards pass it
  through untouched, which this plan doesn't change. (Changed by the 2026-12-13 follow-up.)
- **Footnotes are on** in GitHub's renderer, so the parser turns them on too. An image in a footnote is written without
  GitHub's camo proxy, so the reader's browser fetches it from the outside host.

`heldPosts.reason` is a plain `text` column with no constraint: a new value needs no migration.

## Design

- **Dependency.** `swift-cmark`, pinned to an exact revision, added to `PRPatrolCore` (products `cmark-gfm` and
  `cmark-gfm-extensions`). Extensions attached: table, autolink, strikethrough, tasklist. Raw HTML on.
- **`Posting/RenderCheck.swift`.** Takes a finished comment body and a `SafeguardPolicy`, returns what would load. It
  walks the parsed tree, not the rendered HTML:
  - **Image nodes:** the destination, as the parser decoded it, must pass `Safeguards.imageHost` and the allow list.
  - **Raw HTML nodes (block and inline):** scanned as text, not parsed. Any `<` followed by a loading tag name (`img`,
    `source`, `video`, `audio`, `track`, `picture`, `embed`, `object`, `iframe`, `input`) is a hit, unless it is
    exactly an `<img …>` the safeguards wrote for an allowed domain. Scanning as text covers a tag left open in an HTML
    block that later text completes.
- **Where it runs.** On the whole body, PR Patrol's own fragments included, at each place a body is finished: the
  planner's review body, inline comments and replies; `Answers`; `Resolutions`; `SplitProposals`. Hits go into
  `SafeguardReport` (a new field), so the preview and the posting note already show them.
- **On a hit.**
  - An automatic review is held in Ready to Post under a new `HeldPostReason.renderCheck`, labelled with the domain,
    beside the existing hold for the confidence floor (`PostingService.swift:1009`).
  - A post the user clicks goes out on that click; the preview names what would load first.
  - Replies, resolutions and split proposals already always ask first.

## Phases

1. **Verify and corpus.**
   - Pin the dependency; confirm `swift build` and the app target still build.
   - Confirm `heldPosts.reason` takes a new value without a migration.
   - Write a corpus of inputs with the verdict GitHub gave and the date: the 9 above, the 18 safeguarded outputs from
     2026-12-11, and new ones (an unclosed tag in an HTML block completed by later text, an entity-encoded destination,
     a reference-style image defined in another paragraph, an image in a table, a list and a quote). Each is measured
     against GitHub once, with made-up domains.
2. **`RenderCheck` and its tests**, driven by the corpus. A test renders every kind of body with harmless text and
   expects no hit, so PR Patrol's own fragments never trip it.
3. **Wiring.** The report field, the held reason and its label, the preview note. Tests: an automatic review with a
   hit is held and nothing is sent; a clicked post goes out; the four posting paths each report a hit.
4. **Documents and close.** SPEC §8.1, the risk bullet and the decisions list; README. Full test run. Fast-forward
   `main` locally; no push.

## Decided (owner, 2026-12-12)

1. **Always on, with no setting.** The check is local and costs no request.
2. **A hit holds the whole review**, not only the one comment.
3. **The user's click posts a held item despite a hit**, with the note naming what would load.

## Risks

- **Parser drift.** GitHub doesn't publish its parser version, and Apple's copy can differ. The revision is pinned and
  the corpus records what GitHub said on a date, so a re-measure shows drift.
- **False holds.** GitHub filters the HTML after parsing and removes some of what the check flags. The check errs
  towards holding.

## Not in this plan

- Replacing the safeguards' own code detection with the parser.

Items from this section not built: see .plans/DEFERRED.md. The one left above was built by the 2026-12-13 follow-up (see the status at the top).
