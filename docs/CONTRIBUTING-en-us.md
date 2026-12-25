# Contributing to collector

This document is collector's collaboration playbook: how to propose, review,
and land a change so that someone else — another contributor, or you in a
future session with no memory of this one — can pick up where you left off
without re-deriving context from scratch.

It assumes you've already read [`docs/collector_how_works_en-us.md`](collector_how_works_en-us.md)
(what collector does) and [`docs/SEQUENCE-DIAGRAM-en-us.md`](SEQUENCE-DIAGRAM-en-us.md)
(how it's wired together, file by file). This guide doesn't repeat either —
it's about the *process* around a change, not the architecture itself.

The practices below adapt ideas from Anthropic's
["Harness design for long-running applications"](https://www.anthropic.com/research/harness-design-long-running-apps)
— written about AI agent harnesses, but the underlying problems (self-review
bias, context loss across sessions, vague "is this good?" questions, creeping
complexity) apply just as much to a small human contributor base working
across time, especially one that mixes human and AI-assisted sessions.

## 1. There is already a contract — use it, don't re-derive it

Before writing code, read
[SEQUENCE-DIAGRAM §9 "Extension points overview"](SEQUENCE-DIAGRAM-en-us.md#9-extension-points-overview).
Its table is collector's existing answer to "what does a correct integration
look like" — four independent extension points, each with a fixed entry file
and a fixed set of places it must register:

| # | You're adding... | Must integrate with |
|---|---|---|
| ① | A subdomain/host discovery source | `domains_sources.sh` (sourcing) + `files.sh::joining_subdomains()` (parsing) |
| ② | A scanner | `collector`'s sourcing loop + `domains_recon.sh`/`url_recon.sh` (call site) |
| ③ | A new artifact exposed downstream | `llm_prompt.sh`/`llm_json.sh` + `app.py`/`collector-mcp.py` whitelist |
| ④ | A config section, API key, or notify provider | `conf.d/*.conf(.example)` + `check_binaries.sh` if a new binary is needed |

§11–§14 give the worked registration checklist and sequence diagram for each
one. Don't write a parallel "how do I add a scanner" explanation in a PR
description or a new doc file — link the section instead. If what you're
building doesn't fit one of these four shapes, that's a signal to ask before
coding, not to invent a fifth pattern unilaterally.

**A real example of this contract being violated and fixed**: `sources/*.sh`
files run inside `subdomains_recon()`'s per-source `( source "${f}" ) &`
subshell (see [SEQUENCE-DIAGRAM §10.3](SEQUENCE-DIAGRAM-en-us.md#103-intermediate-file-contract-sourcessh--tmp_dir))
— any function defined there and meant to be called later, from the main
shell, after that subshell has already exited, is gone the instant the
subshell exits. `sources/github.sh` used to define
`github_repos_scan_and_wordlist`/`github_secrets_scan`/`github_wordlist_build`
alongside its real source worker (`github-src`), which worked fine until
`subdomains_recon()`'s sources were parallelized into that subshell pattern —
after that, every call to `github_secrets_scan` (from `domains_recon.sh`,
right after `subdomains_recon()` returns) failed with "command not found",
confirmed on a real run. The fix was moving those three functions into
`functions/github_recon.sh` — a `functions/` file is sourced once, up front,
into the main shell (§1's table, row ①/②), so functions defined there survive
for the rest of the run. Rule of thumb: if a `sources/*.sh` file needs to
expose a function callable *after* `subdomains_recon()` returns, that
function doesn't belong in `sources/`, no matter how closely it's related to
that source's own data.

## 2. Simplification is the default, not a nice-to-have

`docs/TODO.md`'s own intro states this project's standing philosophy: no new
abstraction gets introduced to implement a backlog item — no classes, no
plugin framework, no config DSL. collector is bash + one pattern file per
integration + one Flask route per feature, and every extension is "just
another instance of that same mold." Treat that as binding for new
contributions too, not only for backlog items already written that way.

Concretely:

- **Don't** add a dynamic loader that globs `sources/*.sh` or `scans/*.sh` and
  auto-registers whatever it finds. The explicit arrays
  (`source_files` in `domains_sources.sh`, the `for scan in ...` loop in
  `collector`) *are* the extension mechanism, by design — the friction of
  having to add one line is what makes "is this source actually wired in"
  a one-grep answer instead of a runtime mystery (see §10.3: "there is no
  plugin registry or dynamic discovery").
- **Don't** introduce a class hierarchy or an object wrapper around a
  source/scanner "to make it more extensible." The file skeletons in §11.1/
  §12.1 are the extensibility mechanism; a new abstraction layer on top adds
  a second thing to keep in sync with the array/loop and a second thing for
  the next contributor to learn.
- **Do** reuse existing shared state before adding new state: `curl_options`,
  `IPv4_regex`/`IPv6_regex`, `notify_options` (§10.1) exist precisely so a new
  integration doesn't invent its own timeout policy or regex. If you find
  yourself duplicating one of these, that's the bug to fix, not a reason to
  add a sixth curl flag array.

If you genuinely believe a piece of this needs more structure than the
existing mold provides, say so explicitly in the PR/commit description with
the concrete limitation you hit — don't silently route around the convention.

## 3. Decompose along the existing extension points, not by file

The four extension points in §9 are independent of each other by
construction: a source doesn't know scanners exist, a scanner doesn't know
about the artifact whitelist, config changes don't touch either. If your
change touches two of them — say, a new scanner (②) *and* exposing its output
as a dashboard artifact (③) — treat those as two reviewable units:

- Two commits (or at least two clearly separated diff hunks/paragraphs in one
  commit message), each describable against its own extension-point
  checklist.
- Review each half against its own section (§12 for the scanner, §13 for the
  artifact exposure) independently, rather than eyeballing the whole diff as
  one blob. A scanner that's correctly registered but whose artifact is
  missing from one of the two whitelist copies (`app.py` *and*
  `collector-mcp.py` — see §13.2, "don't forget the other file") is a defect
  in the ③ half, not a vague "mostly done."

This mirrors the article's point about decomposition: a monolithic review of
"the whole takeover-scan change" is more likely to miss that the MCP
whitelist mirror was forgotten than a review that explicitly walks each
extension point's own checklist.

## 4. Write the definition of done before you start, not after

Before starting a `docs/TODO.md` item (or any change of comparable size),
write down — in the commit/PR description, or as a comment on the backlog
item before you touch code — two things:

1. **What "done" means for this specific item.** Not "improve the sources
   that use APIs" (too vague to verify) but the concrete, checkable claim:
   e.g. "every keyed source in `sources/*.sh` echoes a `Fail` log line when
   its curl call returns an empty/invalid response, matching the standard
   log format in §10.2."
2. **How you'll verify it before calling it done.** Name the actual check:
   which script you'll run against which target, which doc section you'll
   re-read after editing it, which file on disk you'll inspect
   (`tmp_dir`/`report_dir` contents, a dashboard page, an MCP tool call
   response) — not "I tested it."

This is the project-sized version of the article's "sprint contract": the
generator (you, writing the change) and the evaluator (you reviewing later,
or someone else) both need something written down to check against, instead
of negotiating "is this good?" after the fact with no shared target.

When the item is actually done, mark it in `docs/TODO.md` using the file's
own existing convention — `~~strikethrough~~ **done — <short note>**` — don't
invent a parallel status scheme (a checkbox list, a separate "completed"
section, a different done-marker). The short note should name what was
verified, not just what was written, e.g. "done — ffuf runs in parallel with
gobuster/dirsearch inside webapp_enum()" (an existing example from the file)
rather than "done — implemented."

## 5. Make "is this correct" a checklist, not a feeling

"Does this look right?" is unanswerable and everyone (including you,
re-reading your own diff) tends to answer it generously. Replace it with
questions that have a yes/no answer, specific to what changed:

**Code touching an extension point** — use §9's table plus the matching
checklist section as the literal review list:

- Source (①): is `<name>.sh` in `source_files` in `domains_sources.sh`? Is
  there a matching `if [ -s "${tmp_dir}/<name>_output.<ext>" ]` block in
  `joining_subdomains()`? Does the API key (if any) exist in **both**
  `apis-recon.conf.example` and the real `apis-recon.conf`?
- Scanner (②): is `<name>.sh` in the `for scan in ...` loop in `collector`?
  Is `<name>_scan` actually called from `domains_recon.sh`/`url_recon.sh`? If
  it takes a URL file argument, is it passed positionally like every other
  scanner (not hardcoded)?
- Artifact exposure (③): is the `ARTIFACT_KINDS`/`RAW_FILES` entry present in
  **both** `app.py` and `collector-mcp.py`? If it merges into findings, does
  `parse_<name>()` exist in both files too?
- Config/secret (④): did a new binary dependency get added to
  `check_binaries.sh`? Did a new secret land in the right `conf.d/apis-*.conf`
  file (recon vs. email) and *not* in `functions.conf`/`operation.conf`?

**Documentation changes** (grounded in this project's own accuracy practice,
restated so it doesn't assume you have anyone's personal tooling):

- `grep -rn` the old name/value across the **whole repo** — not just the file
  you edited — before considering a rename or default-value change "updated."
  Scattered ASCII trees, worked command examples, and diagram labels drift
  silently otherwise.
- If you touched a bilingual pair (`*-en-us.md`/`*-pt-br.md`, or their HTML
  mirrors), diff the heading lists of both files
  (`grep -n "^#" file-en-us.md` vs. `file-pt-br.md`) and confirm they line up
  one-to-one, same section numbers, same order. A renumbering in one language
  that didn't propagate to the other breaks every cross-reference in
  whichever file drifted.
- If a sequence/architecture diagram depicts the pipeline you changed, update
  it explicitly — don't assume the prose edit "covers it." Diagrams are the
  part most likely to be skipped because they're more work to edit than a
  sentence.

Write review criteria this concretely for anything non-trivial, even if
you're the only reviewer. A checklist with real file/function names is far
harder to pass by accident than "looks fine to me."

## 6. A real blocker fails the review — it doesn't average out

Don't score a change as "90% done" or "mostly fine, minor nitpick" when one
of the checklist items in §5 fails. For this project, treat these as hard
blockers, not style notes:

- A new source/scanner/artifact that's missing from **any one** of its
  required registration points (§9's table) — it isn't "a smaller version of
  the feature," it's invisible to the pipeline and will silently produce
  nothing. §10.3 is explicit about this: a source with no matching
  `joining_subdomains()` block runs its curl call and nothing downstream ever
  sees the result.
- An artifact wired into `app.py` but not `collector-mcp.py` (or vice versa)
  — the dashboard and MCP server are meant to offer the same data; a
  one-sided whitelist entry is a regression for whichever consumer was
  skipped, not a TODO for later.
- A doc edit that breaks bilingual structural parity (different section
  counts/numbers between `-en-us` and `-pt-br`, or between the Markdown and
  HTML mirror) — this corrupts every cross-reference past the drift point,
  not just the one paragraph you were updating.
- A new secret hardcoded into `functions.conf`/`operation.conf` instead of a
  gitignored `apis-*.conf` file.

Things that are real but not blockers — flag them, don't block the merge on
them alone: inconsistent whitespace, a slightly different log message
wording than the house format in §10.2 (fix it, but it doesn't invalidate the
rest of the change), a missed opportunity to reuse an existing regex when a
new one that works was written instead (worth a follow-up note, not a
revert).

## 7. Review your own diff like someone else will — against the checklist, not your memory of writing it

collector doesn't currently have more than a small number of regular
contributors, and plenty of changes land as a single person's commit. When
there's no second person available to review before merge, self-review is
the fallback — but self-review against *vibes* is close to useless: people
(and AI-assisted sessions) reliably rate their own fresh work more generously
than an independent pass would. Two adjustments make solo self-review
actually catch things:

- **Review against §5's checklist, not against "does this look right."** The
  checklist doesn't know you wrote the code five minutes ago and already
  believe it works; a yes/no question like "is the `parse_<name>()` mirror
  present in `collector-mcp.py`" either passes or it doesn't.
- **Put a gap between writing and reviewing.** Re-read the diff after a
  break — even a short one — rather than immediately after writing it. The
  self-review that catches a missed registration point is the one done with
  enough distance to read the diff as unfamiliar code, not the one done
  while still holding the whole mental model of "I just wrote this and it's
  fine" in your head.
- If a second contributor *is* available, prefer having them review — even a
  quick pass by someone who didn't write the change outperforms a careful
  solo re-read, for the same reason: they don't share your blind spots about
  what you assumed instead of checked.

## 8. The review checklist itself needs revisiting, not just the code

If a review (self- or otherwise) keeps missing the same category of issue —
say, the `collector-mcp.py` mirror keeps getting forgotten, or bilingual
parity keeps slipping — that's a signal to add that exact check to §5's list
explicitly, not to just fix the instance and move on. The checklist in this
document is a living tool: when you notice it let something real through,
extend it in the same PR that fixes the miss, so the next contributor
inherits the sharper version instead of repeating the same gap.

## 9. Leaving a clean handoff mid-task

collector is mostly worked on by one or a few people, often across sessions
— including AI-assisted sessions that don't carry memory between them.
Stopping mid-task with only an implicit mental model of "where I left off"
is the single easiest way to lose a session's context. Before stopping work
on anything non-trivial, write down (commit message, a note on the
`docs/TODO.md` item, or an explicit scratch note if you're not ready to
commit):

- **Which item** you were working on (link the exact `docs/TODO.md` line/
  bullet, don't paraphrase it from memory).
- **What's actually done** vs. what's planned but not started — be specific
  about files touched, not "mostly done."
- **What you verified** vs. **what you're assuming is still true**. E.g. "I
  confirmed the new source parses correctly against a live domain; I have
  *not* checked whether the API key fallback to `.example` still works with
  it present" — the next session (yours or someone else's) needs to know
  which claims are checked facts and which are untested assumptions, or it
  will waste time re-verifying the checked parts and skip the real gap.
- Any deviation from the plan and why, so the next session doesn't silently
  re-attempt something already tried and rejected.

This is the sprint-contract idea from §4 applied in reverse: just as you
write down what "done" means before starting, write down what's actually
true about the state of the work before stopping.

## 10. This guide itself is not fixed

These practices are sized for collector's current state: a small contributor
base, bash + Flask with the extension-point contract in SEQUENCE-DIAGRAM
§9–§14 as the closest thing to a spec, and minimal automated checking —
`tests/` (pure bash, bash 3.2/Linux: `bash tests/run_tests.sh`) plus CI
(`.github/workflows/ci.yml`, running `bash -n`, shellcheck and the suite). If
any of that changes — the suite grows, CI starts running structural checks,
the contributor base grows — revisit this document rather than assuming it's
still the right process. A review step earns its place by catching real
problems; if a future automated check makes one of the manual checklist items
in §5 redundant, cut it from the manual list instead of running both forever.
