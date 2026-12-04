# Tmux Resurrect Fork
This is my custom fork of the [tmux-resurrect](https://github.com/tmux-plugins/tmux-resurrect) plugin with these changes:
- Sessions are saved as separate snapshots in `sessions/` (alongside `last`), so unopened sessions aren't overwritten by later saves.
- Supports restoring a single session via `scripts/restore.sh` (e.g. on `session-created`), including the newly created session's first pane and without hijacking the active client when other sessions are open.
