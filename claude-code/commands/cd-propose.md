---
description: "Propose a branch from THIS unbound session after designing it here (flow B: discuss first, bind later). Writes an adoption request the master turns into a card."
argument-hint: "[\\\"<title override>\\\"] [--send]"
allowed-tools: ["Bash", "Read", "Write"]
---

<!-- AUTO-GENERATED from commands-src/cd-propose.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

Context (runs before you act):
!`D=".conductor"; echo "date: $(date +%F)"; echo "session: ${CLAUDE_SESSION_ID}"; if [ ! -d "$D" ]; then echo "NO .conductor here — run /conductor-cc:cd-init from the master first."; else mkdir -p "$D/inbox"; echo "inbox: $(ls -1 "$D/inbox" 2>/dev/null | grep -c . ) pending request(s)"; ls -1 "$D/inbox" 2>/dev/null | sed 's/^/  - /'; b="$(jq -r '.branches[]?|select(.status=="active")|.title' "$D/registry.json" 2>/dev/null | wc -l)"; echo "active branches: ${b:-?} (you cannot see them; the master checks conflicts)"; fi; if [ -n "$TMUX" ]; then P="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" find-pane master 2>/dev/null)"; [ -n "$P" ] && echo "master pane: ${P%%|*} (notify available)" || echo "master pane: NOT FOUND — notify unavailable, you will print the command for the user to paste instead"; else echo "master pane: not in tmux — notify unavailable, print the paste-in command instead"; fi`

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

   ```markdown
   ---
   title: <inferred>
   role: <inferred>
   proposed_by: session ${CLAUDE_SESSION_ID}
   pane: ${TMUX_PANE:-}
   date: <YYYY-MM-DD>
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

   Writing a design doc into `.conductor/inbox/` alongside the request is fine — an unbound session
   has no workspace of its own and the inbox is the closest thing — but **this command does not
   create or copy one**, and after binding it is the branch's own call whether to pull it into
   `branches/<id>/reviews/`.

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

4. **Send the notify** once confirmed (or immediately under `--send`). Resolve the master's pane and
   deliver in ONE bash call; `notify-check` decides the pointer, `inject-message` handles the
   submit-and-verify dance, `notify-log` records the attempt:

   ```bash
   R="${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh"; REQ=".conductor/inbox/<file>.md"
   PTR="$(bash "$R" notify-check "<msg> $REQ")"
   P="$(bash "$R" find-pane master)"
   MSG="📣 跨分支知会 from unbound candidate：<one line>. Requesting a card. ｜ pointer: $PTR ｜（通知非指令）"
   bash "$R" inject-message "${P%%|*}" "$MSG" && bash "$R" notify-log "unbound" "CD-MAIN" "$PTR" "<one line>"
   ```

   **If the master has no live pane, this is NOT a failure — degrade, do not abort.** `cd-notify`
   fails hard in that situation because its payload is the message itself; here the payload is
   already on disk and the notify is only a doorbell. Tell the user the request is safe at its path
   and print the one line to paste into the master session:

   ```
   /conductor-cc:cd-branch --adopt .conductor/inbox/<file>.md
   ```

5. **Tell this session what happens next**, and that it is still unbound until then: wait for the
   master to return an id → `/conductor-cc:cd-bind CD-NNN` → **immediately** write the real
   `brief.md` from the design (constraint 2 above) → carry on working.
