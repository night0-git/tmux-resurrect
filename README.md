# Tmux Resurrect Fork

This is my custom fork of the [tmux-resurrect](https://github.com/tmux-plugins/tmux-resurrect) plugin with these changes:
- Sessions are saved as separate snapshots in `sessions/` (alongside `last`), so unopened sessions aren't overwritten by later saves.
- Supports restoring a single session via `scripts/restore.sh` (e.g. on `session-created`), including the newly created session's first pane and without hijacking the active client when other sessions are open.
- Supports safe debounced, event-driven auto-saving via tmux hooks (`@resurrect-auto-save 'on'`).

## Usage

Install with TPM:

```tmux
set -g @plugin 'night0-git/tmux-resurrect'
```

Enable event-driven auto-save:

```tmux
set -g @resurrect-auto-save 'on'
```

Auto-restore a session when it is created:

```tmux
set-hook -g session-created 'run-shell -b "~/.config/tmux/plugins/tmux-resurrect/scripts/restore.sh --pane #{pane_id} --socket #{socket_path} --match-dir --quiet"'
```

### Event-driven auto-save options

- `@resurrect-auto-save`: Set to `'on'` to register tmux hooks for debounced background saves (default: `'off'`).
- `@resurrect-auto-save-debounce`: Quiet period in seconds before running `scripts/save.sh` after an event (default: `3`).
- `@resurrect-auto-save-restore-cooldown`: Cooldown in seconds after a restore finishes before event-driven saves are allowed (default: `5`).
- `@resurrect-auto-save-hooks`: Space-separated list of tmux hooks that trigger `scripts/auto_save.sh`.
- `@resurrect-max-backups`: Maximum number of timestamped `tmux_resurrect_*.txt` backups to keep (default: `20`, set to `0` to disable).

When `scripts/save.sh` is invoked by `scripts/auto_save.sh`, it sets `RESURRECT_SAVE_TRIGGER=auto` (otherwise `manual`) so post-save hooks can distinguish event-driven saves from manual or continuum saves.

### `scripts/restore.sh` flags

- `--session <name>`: Restore only `<name>` from `<resurrect_dir>/sessions/<name>.txt`.
- `--pane <pane_id>`: Target the initial pane of a newly created session. Resolves the session name from the pane if `--session` is omitted, and skips restore if the session has more than one pane or was started with an explicit command.
- `--socket <path>`: Connect to the tmux server at `<path>` (`tmux -S <path>`), useful inside hooks via `#{socket_path}`.
- `--match-dir`: Only restore when at least one saved pane in the snapshot matches the initial pane's `#{pane_current_path}` (requires `--pane`).
- `--quiet`: Suppress the spinner and status messages.
