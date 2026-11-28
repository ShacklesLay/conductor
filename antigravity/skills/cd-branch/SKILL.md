---
name: cd-branch
description: "Create a Conductor branch CARD and brief, or --adopt an unbound session's request into a card (does not open a session). Master only."
---

<!-- AUTO-GENERATED from commands-src/cd-branch.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

**Step 0 — read existing branches + waves** (to place the wave; the id comes from
`alloc-index` in step 2, not from this listing).
Run and read the output:

```bash
jq -r '{branches:[.branches|to_entries[]|{id:.key,status:.value.status,wave:.value.execution_wave,depends_on:.value.depends_on}], waves:.waves}' .conductor/registry.json 2>/dev/null || echo "No .conductor — run /conductor-cc:cd-init first."
echo "--- inbox (pending adoption requests) ---"; ls -1 .conductor/inbox 2>/dev/null | sed 's/^/  /' || echo "  (none)"
```

Request: `$ARGUMENTS`

**Two modes, one card-creation core.** Without `--adopt` you author the brief yourself (flow A:
the requirement is already clear). With `--adopt <request-path>` you adopt a request an unbound
session wrote after designing the work in its own conversation (flow B: discuss first, bind later)
— you create a light card and that session writes the real brief once bound. Steps 1–3 and 6 are
identical in both; only where the brief's content comes from differs.

## Flow A — you author the brief

1. **Judge** the wave and dependencies (this is your job, not a hook's): is this branch `ready_parallel` (runs now from the current snapshot) or `dependent` (needs another branch's output first)? There is no fixed cap on active branches — the bound is the user's attention; if many are already active, ask whether to wrap one up (complete or refresh) rather than refusing. If dependencies are ambiguous, ask the user before creating the card.
2. **Allocate the id — do not derive it yourself.** Run:
   ```bash
   NEW_ID=$(python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-branch/scripts/registry.py" alloc-index .conductor) && echo "$NEW_ID"
   ```
   It allocates under an exclusive lock and persists the bump, so two allocations cannot collide,
   and it clamps a `next_index` that has fallen behind the branches on record. If it fails, STOP and
   report — do **not** fall back to eyeballing the max from the listing above: that is the read which
   crashed on `Invalid numeric literal` the day a non-numeric key existed in `.branches`.
   Build the stable title `[$NEW_ID][W<wave>][<role>] <short purpose>`.
3. **Append the branch to `.conductor/registry.json`** under `.branches["CD-NNN"]` with this shape (status `brief_ready`):
   ```json
   {"title":"<title>","stable_title":"[CD-NNN][W<wave>][<role>] <short>","type":"branch","role":"<role>","status":"brief_ready","execution_wave":<n>,"depends_on":[],"unblocks":[],"start_policy":"current_wave_only","gate_condition":"completion_report_ready","merge_policy":"explicit_user_confirm","based_on_snapshot_id":null,"brief_version":1,"stale":false,"brief_path":".conductor/branches/CD-NNN/brief.md","report_path":".conductor/branches/CD-NNN/completion-report.md","bound_session_id":null}
   ```
   Also add/extend the relevant `.waves[]` entry. (The branch-map.md re-renders automatically.)
4. **Write `.conductor/branches/CD-NNN/brief.md`** — the ONLY context the branch receives from
   the master (later sessions also restore that branch's own `ledger.md` + `wip.md`):
   ```markdown
   # Branch CD-NNN — <title>

   ## Purpose Card
   You are branch CD-NNN: <title>
   Purpose: <one precise outcome>
   Not for: <out of scope>
   Input: master snapshot <id>; approved summaries only
   Output: completion-report.md
   Return to master when: output is ready and the user confirms completion

   ## In scope / Out of scope
   ## Allowed context (this brief + listed files only)
   ## Completion criteria
   ## Global-decision rule
   If you make/imply a decision affecting other branches, scope, naming, or goals, record it
   under "Proposed Global Decisions" in the completion report; it is not binding until the master confirms it.
   ```
5. Do NOT open a session. Tell the user: review the card, then `/conductor-cc:cd-enter CD-NNN` to start the branch in a new tab.

## Flow B — `--adopt <request-path>`

The proposing session already understands the work; you do not need to, and should not try to
reconstruct its design. Your job is the part it cannot do: allocate an id, check the conflict
surface it cannot see, and hand the id back.

0. **Read the request.** Take `title`, `role`, `proposed_by`, `pane` from its front matter and the
   **Expected files touched** section. Judge the wave yourself (step 1 of flow A) — the request
   carries no wave on purpose. `--role` / `--wave` on the command line override.
   If the mandatory expected-files section is missing or empty, STOP and reply to the proposer
   asking for it: without it there is nothing to check, and the whole reason a card must come from
   you is conflict detection.

1. **Allocate the id** exactly as flow A step 2.

2. **Check the conflict surface — evidence first, judgement yours.** Feed every path from the
   expected-files section:
   ```bash
   python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-branch/scripts/conflict_check.py" <path> [<path>...]
   ```
   Read the `note:` lines as well as the hits: they report how many files a directory query expanded
   to and what was skipped. **The tool does not adjudicate and cannot** — it cannot separate a
   branch that has claimed a file from one that merely mentioned it. Rank by level (EXACT first),
   read the quoted lines, and decide. Whatever you conclude goes into the placeholder brief as a
   binding constraint; do not paste raw tool output there.

3. **Create the card** exactly as flow A step 3 (status `brief_ready`), plus `"engine":null` — the
   proposing session records its own engine when it binds.

4. **Move the request into the branch, and write a placeholder brief.**
   ```bash
   mkdir -p .conductor/branches/$NEW_ID
   git mv 2>/dev/null || true   # inbox is not tracked; a plain mv is correct
   mv <request-path> .conductor/branches/$NEW_ID/proposal.md
   ```
   Move it, do not copy: the inbox is a queue, and `ls .conductor/inbox` must keep meaning "requests
   still waiting". **Only you can do this move** — a bound branch may write `branches/<own-id>/*`
   but may not delete from `.conductor/inbox/`, and once bound it cannot even edit the request it
   wrote minutes earlier.

   **Then move the design in, driven by the request's `design_dir:` field** — not by eyeballing what
   sits next to the request:
   ```bash
   # trailing spaces and surrounding quotes are stripped: a value that survives the LLM-written
   # front matter with a stray space must not read as "directory missing".
   DD="$(sed -n 's/^design_dir:[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*$/\1/p' \
         .conductor/branches/$NEW_ID/proposal.md | head -1 | sed 's/^["'"'"']//; s/["'"'"']$//')"
   if [ -n "$DD" ] && [ -d "$DD" ]; then
     mkdir -p ".conductor/branches/$NEW_ID/reviews"
     mv "$DD" ".conductor/branches/$NEW_ID/reviews/" && echo "design moved: $DD"
   elif [ -n "$DD" ]; then
     echo "WARNING: design_dir '$DD' declared but missing — ask the proposer before creating the card"
   fi
   ```
   **Do this at adopt time, not later.** The move has to happen while some command is guaranteed to
   run; deferring it to "the branch will pull it in after binding" is the exact prose rule that has
   already been observed to fail — across the whole history of this flow, not one branch did. Adopt
   time is also the point that does not depend on the proposing session still being alive.

   Why it matters: graduation is triggered **per branch**, at `cd-complete` and at `cd-merge`, each
   enumerating `branches/<id>/reviews/`. The `CD-PROP` holding pen never completes and never merges,
   so a design left there is reached by **no close-out event ever** — it neither graduates into
   `docs/` nor dies with an archived branch. This `mv` is its only route back under an owner.

   Then write `.conductor/branches/$NEW_ID/brief.md` — deliberately thin, because it is about to be
   overwritten:
   ```markdown
   # Branch CD-NNN — <title from request>

   > 🟡 Placeholder brief (flow B). The bound session replaces this with the real one.
   > Proposal: `proposal.md` (this directory)

   ## First act after binding: replace this file
   Not ceremony. `cd-refresh` rebuilds a session from durable files (`brief.md` + `ledger.md` +
   `wip.md`), so a design that
   lives in the transcript evaporates; and `cd-merge-verify` opens by checking the delivery against
   the brief, so an empty brief degrades adversarial verification into a self-consistency check.
   Also do the touchpoint-0 ownership pass here (in flow B it is yours, not the master's): for each
   completion criterion, ask whose file ownership it lands in. Anything that needs another branch's
   workspace, or a machine-generated artifact you cannot drive, must be handed over explicitly or
   marked a master action — do not leave the branch to hit the wall.

   ## Conflict surface (checked at card creation — YOUR adjudication, not raw tool output)
   <what you concluded, as constraints: which paths are claimed by whom, what is off limits,
    what merely needs coordination. "Checked, no live branch holds any of these" is a valid entry.>

   ## Global-decision rule
   If you make/imply a decision affecting other branches, scope, naming, or goals, record it
   under "Proposed Global Decisions" in the completion report; it is not binding until the master confirms it.
   ```

5. **Hand the id back to the proposing session.** It is unbound, so it carries no `@cd_branch` and
   `find-pane` cannot see it — brand its pane first, which is also exactly what it needs:
   ```bash
   R="${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-branch/scripts/cd-tmux.sh"
   bash "$R" brand-pane "$NEW_ID" "<pane from the request>"
   bash "$R" deliver "$NEW_ID" "📣 …: card $NEW_ID created. Run /conductor-cc:cd-bind $NEW_ID, then write the real brief. Conflict surface is in the placeholder brief. ｜ pointer: path:.conductor/branches/$NEW_ID/brief.md"
   ```
   Branding before the bind is safe and useful: the option is inert metadata, `cd-bind` re-stamps
   the same value, in the meantime a resume of that session can recover its identity from it, and
   it is what lets `deliver` address the session by id (`deliver` never takes a raw pane id).
   **If the request had no `pane`, that pane is gone, or `deliver` exits non-zero, do not retry** —
   print the id and the `cd-bind` line for the user to relay. The card exists either way; nothing
   is lost. Do not report the hand-back as done on a non-zero exit: that message is the only thing
   telling the proposing session its card exists.

6. **Validate and re-render** (both flows):
   ```bash
   python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-branch/scripts/registry.py" validate .conductor
   python3 "${AGY_CONFIG_DIR:-$HOME/.gemini/config}/skills/cd-branch/scripts/registry.py" render-branch-map .conductor
   ```
   Do NOT open a session: in flow B the proposing session becomes the branch, so there is nothing
   to spawn — telling the user to run `cd-enter` here would start a second, empty one.
