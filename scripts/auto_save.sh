#!/usr/bin/env bash

CURRENT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

TMUX_SOCKET=""
while [ "$#" -gt 0 ]; do
	case "$1" in
		--socket)
			TMUX_SOCKET="${2:-}"
			shift 2
			;;
		*)
			shift
			;;
	esac
done

if [ -n "$TMUX_SOCKET" ]; then
	tmux() {
		command tmux -S "$TMUX_SOCKET" "$@"
	}
fi

# Derive runtime_dir before sourcing helpers.sh so burst triggers exit without calling tmux.
if [ -n "$TMUX_SOCKET" ]; then
	key="$(printf '%s' "$TMUX_SOCKET" | tr -cs '[:alnum:]_.-' '_')"
	runtime_dir="${XDG_RUNTIME_DIR:-/tmp}/tmux-resurrect-${key}"
else
	source "$CURRENT_DIR/variables.sh"
	source "$CURRENT_DIR/helpers.sh"
	runtime_dir="$(resurrect_runtime_dir)"
fi

mkdir -p "$runtime_dir"
ts_file="${runtime_dir}/auto_save.ts"
lock_file="${runtime_dir}/auto_save.lock"

now="${EPOCHSECONDS:-$(date +%s)}"
printf '%s\n' "$now" > "$ts_file"

# If another debouncer is already waiting, let it pick up the updated timestamp.
if command -v flock >/dev/null 2>&1; then
	exec 9>"$lock_file"
	flock -n 9 || exit 0
fi

source "$CURRENT_DIR/variables.sh"
source "$CURRENT_DIR/helpers.sh"

debounce="$(get_tmux_option "$auto_save_debounce_option" "$default_auto_save_debounce")"
cooldown="$(get_tmux_option "$auto_save_restore_cooldown_option" "$default_auto_save_restore_cooldown")"
[[ "$debounce" =~ ^[0-9]+$ ]] || debounce="$default_auto_save_debounce"
[[ "$cooldown" =~ ^[0-9]+$ ]] || cooldown="$default_auto_save_restore_cooldown"

read_ts() {
	local val
	val="$(cat "$ts_file" 2>/dev/null || echo "0")"
	[[ "$val" =~ ^[0-9]+$ ]] && echo "$val" || echo "0"
}

while true; do
	last_event="$(read_ts)"
	now="${EPOCHSECONDS:-$(date +%s)}"
	remaining=$(( last_event + debounce - now ))
	if [ "$remaining" -gt 0 ]; then
		sleep "$remaining"
		continue
	fi

	# Wait while a restore is running so we do not snapshot a half-restored session.
	if restore_is_active "$runtime_dir"; then
		sleep 1
		continue
	fi

	last_restore="$(last_restore_timestamp "$runtime_dir")"
	[[ "$last_restore" =~ ^[0-9]+$ ]] || last_restore=0

	# Discard events that fired before or during a restore.
	if [ "$last_event" -le "$last_restore" ]; then
		latest_event="$(read_ts)"
		if [ "$latest_event" -gt "$last_event" ]; then
			continue
		fi
		exit 0
	fi

	# Wait out the post-restore cooldown so restored processes finish starting.
	now="${EPOCHSECONDS:-$(date +%s)}"
	cooldown_remaining=$(( last_restore + cooldown - now ))
	if [ "$cooldown_remaining" -gt 0 ]; then
		sleep "$cooldown_remaining"
		continue
	fi

	latest_event="$(read_ts)"
	if [ "$latest_event" -gt "$last_event" ]; then
		continue
	fi

	# Bail out cleanly if the tmux server has already exited.
	tmux list-sessions >/dev/null 2>&1 || exit 0

	if [ -n "$TMUX_SOCKET" ]; then
		"$CURRENT_DIR/save.sh" --quiet --auto --socket "$TMUX_SOCKET" >/dev/null 2>&1
	else
		"$CURRENT_DIR/save.sh" --quiet --auto >/dev/null 2>&1
	fi

	# Run another cycle if a new event arrived while save.sh was running.
	latest_event="$(read_ts)"
	if [ "$latest_event" -le "$last_event" ]; then
		exit 0
	fi
done
