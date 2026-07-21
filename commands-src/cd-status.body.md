Present the above as a compact **Today View**: Active now / Planned / Blocked / Merge pending, plus any staleness warnings.

Argument handling for `$ARGUMENTS`:
- If it contains `--unlock`: run `touch .conductor/.firewall-off` to downgrade the master read-firewall from deny to ask for this project, and tell the user to `/conductor-cc:cd-status --lock` (or `rm .conductor/.firewall-off`) to restore it.
- If it contains `--lock`: run `rm -f .conductor/.firewall-off` to restore strict enforcement.

Also prune obviously stale bindings if you notice branches that are `merged`/`rejected`/`archived` still holding a `bound_session_id`.
