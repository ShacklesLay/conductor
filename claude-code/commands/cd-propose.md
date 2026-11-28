---
description: "Propose a branch from THIS unbound session after designing it here (flow B: discuss first, bind later). Writes an adoption request the master turns into a card."
argument-hint: "[\\\"<title override>\\\"] [--send]"
allowed-tools: ["Bash", "Read", "Write"]
---

<!-- AUTO-GENERATED from commands-src/cd-propose.{body.md,meta.yaml} by sync-commands.sh — DO NOT EDIT. Change the source and re-run. -->

Context (runs before you act):
!`PANE="$(python3 "${CLAUDE_PLUGIN_ROOT}/scripts/session-pane.py" "${CLAUDE_SESSION_ID}")"; echo "current pane: $PANE"; D=".conductor"; echo "date: $(date +%F)"; echo "session: ${CLAUDE_SESSION_ID}"; if [ ! -d "$D" ]; then echo "NO .conductor here — run /conductor-cc:cd-init from the master first."; else mkdir -p "$D/inbox"; echo "inbox: $(ls -1 "$D/inbox" 2>/dev/null | grep -c . ) pending request(s)"; ls -1 "$D/inbox" 2>/dev/null | sed 's/^/  - /'; b="$(jq -r '.branches[]?|select(.status=="active")|.title' "$D/registry.json" 2>/dev/null | wc -l)"; echo "active branches: ${b:-?} (you cannot see them; the master checks conflicts)"; fi; if [ -n "$TMUX" ]; then P="$(bash "${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh" find-pane master 2>/dev/null)"; [ -n "$P" ] && echo "master pane: ${P%%|*} (notify available)" || echo "master pane: NOT FOUND — notify unavailable, you will print the command for the user to paste instead"; else echo "master pane: not in tmux — notify unavailable, print the paste-in command instead"; fi`

Request: `$ARGUMENTS`

You are an **unbound** session proposing a branch adoption request for the master (Flow B: discuss first, bind later).

**Three constraints:**
1. Master creates the card — never edit `.conductor/registry.json` yourself.
2. Immediately after binding (`/cd-bind CD-NNN`), replace the placeholder `brief.md` with the real brief.
3. Always list **Expected files touched** so the master can run `conflict_check.py`.

**Steps:**
1. **Infer title and role** from this conversation (`build | data | eval | infra | research | plan | audit | docs | maint`; `$ARGUMENTS` overrides title). Do not infer a wave.
2. **Write `.conductor/inbox/<YYYY-MM-DD>-<slug>.md`** (~25 lines; pointers only, do not copy the design):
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
   ## Expected files touched
   - new in repo: ...
   - changed in repo: ...
   - outside repo / gitignored: ...
   ## Where the design lives
   - <existing path/commit, or "in this session's context only">
   ```
   Put any pre-bind design/review artifacts in `.conductor/branches/CD-PROP/reviews/<YYYY-MM-DD>-<slug>/` and record that path in `design_dir:` so `--adopt` / `cd-bind` moves them into the branch's `reviews/` automatically.
3. **Show the user a short summary and pause for confirmation** (skip only if `--send` was passed).
4. **Ring the master via Orca mailbox** (in ONE call):
   ```bash
   R="${CLAUDE_PLUGIN_ROOT}/scripts/cd-tmux.sh"; REQ=".conductor/inbox/<file>.md"
   bash "$R" notify --to master --path "$REQ" "<one-line summary>. Requesting card via /cd-branch --adopt $REQ"
   ```
   If `notify` exits non-zero (no live master), the request file is still safe on disk — give the user `/cd-branch --adopt $REQ` to paste in master.
5. Wait for the master's card ID → run `/cd-bind CD-NNN` → write the real `brief.md`.
