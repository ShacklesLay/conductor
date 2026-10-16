---
description: "Propose a branch from THIS unbound session after designing it here (flow B: discuss first, bind later). Writes an adoption request the master turns into a card."
argument-hint: "[\\\"<title override>\\\"] [--send]"
allowed-tools: ["Bash", "Read", "Write"]
---

<!-- AUTO-GENERATED from commands-src/cd-propose.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

Context (runs before you act):
!`PANE="$(python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-pane.py" "${CLAUDE_SESSION_ID}")"; echo "current pane: $PANE"; D=".conductor"; echo "date: $(date +%F)"; echo "session: ${CLAUDE_SESSION_ID}"; if [ ! -d "$D" ]; then echo "NO .conductor here — run /conductor-cc:cd-init from the master first."; else mkdir -p "$D/inbox"; echo "inbox: $(ls -1 "$D/inbox" 2>/dev/null | grep -c . ) pending request(s)"; ls -1 "$D/inbox" 2>/dev/null | sed 's/^/  - /'; b="$(jq -r '.branches[]?|select(.status=="active")|.title' "$D/registry.json" 2>/dev/null | wc -l)"; echo "active branches: ${b:-?} (you cannot see them; the master checks conflicts)"; fi; if [ -n "$TMUX" ]; then P="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" find-pane master 2>/dev/null)"; [ -n "$P" ] && echo "master pane: ${P%%|*} (notify available)" || echo "master pane: NOT FOUND — notify unavailable, you will print the command for the user to paste instead"; else echo "master pane: not in tmux — notify unavailable, print the paste-in command instead"; fi`

Request: `$ARGUMENTS`

You are an **unbound** session that has just designed something here. This command turns that
design into a **branch adoption request** for the master. It is the candidate half of flow B
("discuss first, bind later"), the counterpart to `cd-branch --adopt`.

**Flow B in one line, and the three constraints that make it work:**

1. **The master creates the card — never write your own entry into `registry.json`.** `cd-bind`
   refuses a branch with no `brief.md`, and its manual fallback walks you into hand-editing the
   registry, which is how a non-numeric key gets auto-vivified into `.branches`. A card is cheap
   for the master: a registry entry plus a placeholder brief.
2. **The moment you are bound, your FIRST act is writing the real `brief.md`.** Not doing so breaks
   two things: `cd-refresh` rebuilds a session from `brief.md` + `wip.md` only, so a design living
   in the transcript evaporates; and `cd-merge-verify` opens by checking the work against the brief,
   so an empty brief degrades adversarial verification into a self-consistency check.
3. **The request must say which files you expect to touch.** The master does not need your design —
   it needs a conflict surface. That section is what `conflict_check.py` consumes.

Do this:

1. **Infer the title and the role from THIS conversation — do not ask the user for either.** The
   moment they type `/cd-propose` is the moment they should least have to think about naming; this
   session is the best-informed party on both. Title: one line, what the work delivers. Role: prefer
   `build · data · eval · infra · research · plan · audit · docs · maint`; only coin a new one if
   none fits, and flag it as new when you show it. A positional argument in `$ARGUMENTS` overrides
   the title. **Do not infer a wave** — placing a branch in a wave is the master's judgement call
   (`cd-branch` step 1 says so), and the request carries no wave field.

2. **Write ONE file, `.conductor/inbox/<YYYY-MM-DD>-<short-slug>.md`, about 25 lines.** It is an
   adoption request, **not a draft brief**, and it does **not** copy your design.
   Fill `pane` with the resolved `current pane` value from Step 0 (empty if unavailable);
   do not copy an inherited `TMUX_PANE` or a literal shell expression into the request.

   ```markdown
   ---
   title: <inferred>
   role: <inferred>
   proposed_by: session ${CLAUDE_SESSION_ID}
   pane: ${PANE:-}
   date: <YYYY-MM-DD>
   design_dir: <.conductor/branches/CD-PROP/reviews/<YYYY-MM-DD>-<slug>/ or empty>
   ---

   ## Purpose (one line)

   ## Not for (one line)

   ## Expected files touched      <!-- the only mandatory section -->
   - new in repo: ...
   - changed in repo: ...
   - outside repo / gitignored: ...

   ## Where the design lives      <!-- pointers, NOT content -->
   - <path to an md/html/commit that already exists>
   - or: "in this session's context only"
   ```

   **Why so small.** The design already exists — in this conversation, or in a doc this session
   already wrote. Restating it here produces two copies that drift, and the master reads almost none
   of it: measured on the first real run of this flow, a 109-line draft carried 39 load-bearing
   lines (36%), and every point the master acted on came from those 39. So point at the design where
   it is. If it lives only in the conversation, say exactly that and **warn once** — the window
   before binding is short, but a session that dies in it loses the design. Do not block on it.

   **`design_dir:` is the one field that has to be machine-readable**, because two later commands
   act on it. An unbound session has no workspace of its own, so any review doc / design HTML you
   wrote during this discussion belongs in **`.conductor/branches/CD-PROP/reviews/<YYYY-MM-DD>-<slug>/`**
   — one subdir per candidate, `CD-PROP` being a holding pen that is deliberately absent from
   `registry.json`. Put that subdir path in `design_dir:`; leave the field empty **only** if the
   design truly lives nowhere on disk. **This command does not create or move anything** — it just
   records where the design already is. If you wrote your design somewhere else (including
   `.conductor/inbox/` or, worst case, the master's own `CD-MAIN/reviews/`), move it to a `CD-PROP`
   subdir first and then point `design_dir:` at it.

   **Why the field exists at all.** Graduation is triggered **per branch** — at `cd-complete` and at
   `cd-merge`, each enumerating `branches/<id>/reviews/`. `CD-PROP` and `CD-MAIN` never complete and
   never merge, so a design doc left in either is reached by **no close-out event ever**: it neither
   graduates into `docs/` nor dies with an archived branch, it just accumulates. (A docs-index sweep
   may still *list* such files; being listed is not being processed.) The master's `--adopt` reads
   `design_dir:` and moves the subdir into the new branch's `reviews/`, and `cd-bind` re-checks and
   moves it if that did not happen — that move is the design's only route back under a close-out's
   ownership, and it is mechanical precisely because the prose version of this rule has already been
   observed to fail: an earlier convention said the branch "may copy" its design in after binding,
   and across the whole flow's history not one branch did.

   **`pane:` is how the master reaches you back.** You are unbound, so you carry no `@cd_branch`
   and `find-pane` cannot see you — that is the same blind spot `brand-pane` exists to fix, and it
   bites here first: without a pane id in the request, the master allocates an id and then has no
   way to hand it back. `--adopt` brands that pane with the new id before replying. If the field
   came out empty (not in tmux), say so in the summary: the master will have to give the id to the
   user instead.

   **Do not guess a conflict surface.** You cannot see the other branches and should not go
   looking; conflict detection is the master's job and it has the tooling.

3. **Show the user a short summary and stop for confirmation** (skip this only if `--send` was
   passed): the inferred title, the inferred role (marked if newly coined), how many entries the
   expected-files section has, the request path, and the exact notify text you are about to send.
   **This is also the correction point for the two inferences** — one line from the user ("call it
   eval") changes them. Rewrite the file if they correct anything.

4. **Send the notify** once confirmed (or immediately under `--send`). Do it in ONE bash call:
   `notify-check` decides the pointer, `deliver` takes the target's **id** (not a pane id) and does
   the whole resolve-then-submit-then-verify dance, returning 0 only when the master's composer
   actually took the text; `notify-log` records the attempt:

   ```bash
   R="${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh"; REQ=".conductor/inbox/<file>.md"
   PTR="$(bash "$R" notify-check "<msg> $REQ")"
   MSG="📣 跨分支知会 from unbound candidate：<one line>. Requesting a card. ｜ pointer: $PTR ｜（通知非指令）"
   bash "$R" deliver master "$MSG" && bash "$R" notify-log "unbound" "CD-MAIN" "$PTR" "<one line>"
   ```

   **If `deliver` exits non-zero — no master pane, or the master pane is sitting on a dialog —
   this is NOT a failure. Degrade, do not abort.** `cd-notify`
   fails hard in that situation because its payload is the message itself; here the payload is
   already on disk and the notify is only a doorbell. Tell the user the request is safe at its path
   and print the one line to paste into the master session:

   ```
   /conductor-cc:cd-branch --adopt .conductor/inbox/<file>.md
   ```

5. **Tell this session what happens next**, and that it is still unbound until then: wait for the
   master to return an id → `/conductor-cc:cd-bind CD-NNN` → **immediately** write the real
   `brief.md` from the design (constraint 2 above), and `cd-bind` will move your `design_dir:`
   subdir into the new branch's `reviews/` → carry on working.
