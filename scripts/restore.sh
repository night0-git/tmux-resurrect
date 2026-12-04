#!/usr/bin/env bash

CURRENT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"

SINGLE_SESSION_MODE="false"
TARGET_SESSION=""
TARGET_PANE=""
TMUX_SOCKET=""
MATCH_DIR="false"
QUIET_MODE="false"

while [ "$#" -gt 0 ]; do
	case "$1" in
		--session)
			SINGLE_SESSION_MODE="true"
			TARGET_SESSION="${2:-}"
			shift 2
			;;
		--pane)
			SINGLE_SESSION_MODE="true"
			TARGET_PANE="${2:-}"
			shift 2
			;;
		--socket)
			TMUX_SOCKET="${2:-}"
			shift 2
			;;
		--match-dir)
			MATCH_DIR="true"
			shift
			;;
		--quiet)
			QUIET_MODE="true"
			shift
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

source "$CURRENT_DIR/variables.sh"
source "$CURRENT_DIR/helpers.sh"
source "$CURRENT_DIR/process_restore_helpers.sh"
source "$CURRENT_DIR/spinner_helpers.sh"

# delimiter
d=$'\t'

# Global variable.
# Used during the restore: if a pane already exists from before, it is
# saved in the array in this variable. Later, process running in existing pane
# is also not restored. That makes the restoration process more idempotent.
EXISTING_PANES_VAR=""

RESTORING_FROM_SCRATCH="false"

RESTORE_PANE_CONTENTS="false"

INITIAL_PANE_WINDOW=""
INITIAL_PANE_PATH=""
INITIAL_PANE_REALPATH=""
REUSED_INITIAL_PANE="false"

is_single_session_restore() {
	[ "$SINGLE_SESSION_MODE" == "true" ]
}

is_quiet_mode() {
	[ "$QUIET_MODE" == "true" ]
}

resurrect_file() {
	if is_single_session_restore; then
		session_resurrect_file "$TARGET_SESSION"
	else
		last_resurrect_file
	fi
}

unescape_dir() {
	local dir="${1#:}"
	dir="${dir//\\ / }"
	dir="${dir/#\~/$HOME}"
	printf '%s' "$dir"
}

full_restore_running() {
	ps -eo pid=,args= 2>/dev/null |
		awk -v self="$$" '$1 != self && $0 ~ /tmux-resurrect\/scripts\/restore\.sh/ && $0 !~ /--(session|pane)/ { found=1; exit } END { exit !found }'
}

prepare_single_session_restore() {
	if [ -z "$TARGET_SESSION" ] && [ -n "$TARGET_PANE" ]; then
		TARGET_SESSION="$(tmux display-message -p -t "$TARGET_PANE" '#{session_name}' 2>/dev/null)" || return 1
	fi
	[ -n "$TARGET_SESSION" ] || return 1
	case "$TARGET_SESSION" in
		*/*) return 1 ;;
	esac

	local snapshot="$(resurrect_file)"
	[ -f "$snapshot" ] || return 1

	if [ -n "$TARGET_PANE" ]; then
		local pane_count="$(tmux list-panes -s -t "=$TARGET_SESSION" 2>/dev/null | wc -l)"
		[ "$pane_count" -eq 1 ] || return 1

		local start_cmd="$(tmux display-message -p -t "$TARGET_PANE" '#{pane_start_command}' 2>/dev/null || true)"
		[ -z "$start_cmd" ] || return 1

		INITIAL_PANE_WINDOW="$(tmux display-message -p -t "$TARGET_PANE" '#{window_index}' 2>/dev/null)" || return 1
		INITIAL_PANE_PATH="$(tmux display-message -p -t "$TARGET_PANE" '#{pane_current_path}' 2>/dev/null)" || return 1
		[ -n "$INITIAL_PANE_PATH" ] || return 1
		INITIAL_PANE_REALPATH="$(realpath -m "$INITIAL_PANE_PATH" 2>/dev/null || printf '%s' "$INITIAL_PANE_PATH")"

		if [ "$MATCH_DIR" == "true" ]; then
			local dir_matches=0 line_type raw_dir saved_dir saved_real
			while IFS=$d read -r line_type _ _ _ _ _ _ raw_dir _; do
				[ "$line_type" = "pane" ] || continue
				saved_dir="$(unescape_dir "$raw_dir")"
				saved_real="$(realpath -m "$saved_dir" 2>/dev/null || printf '%s' "$saved_dir")"
				if [ "$saved_real" = "$INITIAL_PANE_REALPATH" ]; then
					dir_matches=1
					break
				fi
			done < "$snapshot"
			[ "$dir_matches" -eq 1 ] || return 1
		fi
	fi
	return 0
}

is_line_type() {
	local line_type="$1"
	local line="$2"
	echo "$line" |
		\grep -q "^$line_type"
}

check_saved_session_exists() {
	local file="$(resurrect_file)"
	if [ ! -f "$file" ]; then
		if ! is_quiet_mode; then
			display_message "Tmux resurrect file not found!"
		fi
		return 1
	fi
}

pane_exists() {
	local session_name="$1"
	local window_number="$2"
	local pane_index="$3"
	tmux list-panes -t "=${session_name}:${window_number}" -F "#{pane_index}" 2>/dev/null |
		\grep -q "^$pane_index$"
}

register_existing_pane() {
	local session_name="$1"
	local window_number="$2"
	local pane_index="$3"
	local pane_custom_id="${session_name}:${window_number}:${pane_index}"
	local delimiter=$'\t'
	EXISTING_PANES_VAR="${EXISTING_PANES_VAR}${delimiter}${pane_custom_id}"
}

is_pane_registered_as_existing() {
	local session_name="$1"
	local window_number="$2"
	local pane_index="$3"
	local pane_custom_id="${session_name}:${window_number}:${pane_index}"
	[[ "$EXISTING_PANES_VAR" =~ "$pane_custom_id" ]]
}

restore_from_scratch_true() {
	RESTORING_FROM_SCRATCH="true"
}

is_restoring_from_scratch() {
	[ "$RESTORING_FROM_SCRATCH" == "true" ]
}

restore_pane_contents_true() {
	RESTORE_PANE_CONTENTS="true"
}

is_restoring_pane_contents() {
	[ "$RESTORE_PANE_CONTENTS" == "true" ]
}

restored_session_0_true() {
	RESTORED_SESSION_0="true"
}

has_restored_session_0() {
	[ "$RESTORED_SESSION_0" == "true" ]
}

window_exists() {
	local session_name="$1"
	local window_number="$2"
	tmux list-windows -t "=$session_name" -F "#{window_index}" 2>/dev/null |
		\grep -q "^$window_number$"
}

session_exists() {
	local session_name="$1"
	tmux has-session -t "=$session_name" 2>/dev/null
}

first_window_num() {
	tmux show -gv base-index
}

tmux_socket() {
	if [ -n "$TMUX_SOCKET" ]; then
		echo "$TMUX_SOCKET"
	else
		echo $TMUX | cut -d',' -f1
	fi
}

# Tmux option stored in a global variable so that we don't have to "ask"
# tmux server each time.
cache_tmux_default_command() {
	local default_shell="$(get_tmux_option "default-shell" "")"
	local opt=""
	if [ "$(basename "$default_shell")" == "bash" ]; then
		opt="-l "
	fi
	export TMUX_DEFAULT_COMMAND="$(get_tmux_option "default-command" "$opt$default_shell")"
}

tmux_default_command() {
	echo "$TMUX_DEFAULT_COMMAND"
}

pane_creation_command() {
	echo "cat '$(pane_contents_file "restore" "${1}:${2}.${3}")'; exec $(tmux_default_command)"
}

new_window() {
	local session_name="$1"
	local window_number="$2"
	local dir="$3"
	local pane_index="$4"
	local pane_id="${session_name}:${window_number}.${pane_index}"
	dir="${dir/#\~/$HOME}"
	if is_restoring_pane_contents && pane_contents_file_exists "$pane_id"; then
		local pane_creation_command="$(pane_creation_command "$session_name" "$window_number" "$pane_index")"
		tmux new-window -d -t "=${session_name}:${window_number}" -c "$dir" "$pane_creation_command"
	else
		tmux new-window -d -t "=${session_name}:${window_number}" -c "$dir"
	fi
}

new_session() {
	local session_name="$1"
	local window_number="$2"
	local dir="$3"
	local pane_index="$4"
	local pane_id="${session_name}:${window_number}.${pane_index}"
	if is_restoring_pane_contents && pane_contents_file_exists "$pane_id"; then
		local pane_creation_command="$(pane_creation_command "$session_name" "$window_number" "$pane_index")"
		TMUX="" tmux -S "$(tmux_socket)" new-session -d -s "$session_name" -c "$dir" "$pane_creation_command"
	else
		TMUX="" tmux -S "$(tmux_socket)" new-session -d -s "$session_name" -c "$dir"
	fi
	# change first window number if necessary
	local created_window_num="$(first_window_num)"
	if [ $created_window_num -ne $window_number ]; then
		tmux move-window -s "=${session_name}:${created_window_num}" -t "=${session_name}:${window_number}"
	fi
}

new_pane() {
	local session_name="$1"
	local window_number="$2"
	local dir="$3"
	local pane_index="$4"
	local pane_id="${session_name}:${window_number}.${pane_index}"
	local split_flags=()
	if is_single_session_restore; then
		split_flags=(-d)
	fi
	if is_restoring_pane_contents && pane_contents_file_exists "$pane_id"; then
		local pane_creation_command="$(pane_creation_command "$session_name" "$window_number" "$pane_index")"
		tmux split-window "${split_flags[@]}" -t "=${session_name}:${window_number}" -c "$dir" "$pane_creation_command"
	else
		tmux split-window "${split_flags[@]}" -t "=${session_name}:${window_number}" -c "$dir"
	fi
	# minimize window so more panes can fit
	tmux resize-pane -t "=${session_name}:${window_number}" -U "999"
}

restore_pane() {
	local pane="$1"
	while IFS=$d read -r line_type session_name window_number window_active window_flags pane_index pane_title dir pane_active pane_command pane_full_command; do
		dir="$(unescape_dir "$dir")"
		if [ ! -d "$dir" ] && [ -n "$INITIAL_PANE_PATH" ]; then
			dir="$INITIAL_PANE_PATH"
		fi
		pane_full_command="$(remove_first_char "$pane_full_command")"
		if [ "$session_name" == "0" ]; then
			restored_session_0_true
		fi
		if is_single_session_restore && [ -n "$TARGET_PANE" ] && [ "$REUSED_INITIAL_PANE" == "false" ]; then
			if [ "$window_number" != "$INITIAL_PANE_WINDOW" ]; then
				tmux move-window -s "=${session_name}:${INITIAL_PANE_WINDOW}" -t "=${session_name}:${window_number}"
			fi
			local saved_real="$(realpath -m "$dir" 2>/dev/null || printf '%s' "$dir")"
			if [ "$saved_real" != "$INITIAL_PANE_REALPATH" ] || (is_restoring_pane_contents && pane_contents_file_exists "${session_name}:${window_number}.${pane_index}"); then
				new_pane "$session_name" "$window_number" "$dir" "$pane_index"
				tmux kill-pane -t "$TARGET_PANE"
			fi
			REUSED_INITIAL_PANE="true"
		elif pane_exists "$session_name" "$window_number" "$pane_index"; then
			if is_restoring_from_scratch; then
				# overwrite the pane
				# happens only for the first pane if it's the only registered pane for the whole tmux server
				local pane_id="$(tmux display-message -p -F "#{pane_id}" -t "=${session_name}:${window_number}")"
				new_pane "$session_name" "$window_number" "$dir" "$pane_index"
				tmux kill-pane -t "$pane_id"
			else
				# Pane exists, no need to create it!
				# Pane existence is registered. Later, its process also won't be restored.
				register_existing_pane "$session_name" "$window_number" "$pane_index"
			fi
		elif window_exists "$session_name" "$window_number"; then
			new_pane "$session_name" "$window_number" "$dir" "$pane_index"
		elif session_exists "$session_name"; then
			new_window "$session_name" "$window_number" "$dir" "$pane_index"
		else
			new_session "$session_name" "$window_number" "$dir" "$pane_index"
		fi
		# set pane title
		tmux select-pane -t "=${session_name}:${window_number}.${pane_index}" -T "$pane_title"
	done < <(printf '%s\n' "$pane")
}

restore_state() {
	local state="$1"
	echo "$state" |
	while IFS=$d read line_type client_session client_last_session; do
		tmux switch-client -t "$client_last_session"
		tmux switch-client -t "$client_session"
	done
}

restore_grouped_session() {
	local grouped_session="$1"
	echo "$grouped_session" |
	while IFS=$d read line_type grouped_session original_session alternate_window active_window; do
		TMUX="" tmux -S "$(tmux_socket)" new-session -d -s "$grouped_session" -t "$original_session"
	done
}

restore_active_and_alternate_windows_for_grouped_sessions() {
	local grouped_session="$1"
	echo "$grouped_session" |
	while IFS=$d read line_type grouped_session original_session alternate_window_index active_window_index; do
		alternate_window_index="$(remove_first_char "$alternate_window_index")"
		active_window_index="$(remove_first_char "$active_window_index")"
		if [ -n "$alternate_window_index" ]; then
			tmux switch-client -t "${grouped_session}:${alternate_window_index}"
		fi
		if [ -n "$active_window_index" ]; then
			tmux switch-client -t "${grouped_session}:${active_window_index}"
		fi
	done
}

never_ever_overwrite() {
	local overwrite_option_value="$(get_tmux_option "$overwrite_option" "")"
	[ -n "$overwrite_option_value" ]
}

detect_if_restoring_from_scratch() {
	if never_ever_overwrite; then
		return
	fi
	local total_number_of_panes="$(tmux list-panes -a | wc -l | sed 's/ //g')"
	if [ "$total_number_of_panes" -eq 1 ]; then
		restore_from_scratch_true
	fi
}

detect_if_restoring_pane_contents() {
	if capture_pane_contents_option_on; then
		cache_tmux_default_command
		restore_pane_contents_true
	fi
}

# functions called from main (ordered)

restore_all_panes() {
	if ! is_single_session_restore; then
		detect_if_restoring_from_scratch   # sets a global variable
	fi
	detect_if_restoring_pane_contents  # sets a global variable
	if is_restoring_pane_contents; then
		pane_content_files_restore_from_archive
	fi
	while read -r line; do
		if is_line_type "pane" "$line"; then
			restore_pane "$line"
		fi
	done < "$(resurrect_file)"
}

handle_session_0() {
	if is_restoring_from_scratch && ! has_restored_session_0; then
		local current_session="$(tmux display -p "#{client_session}")"
		if [ "$current_session" == "0" ]; then
			tmux switch-client -n
		fi
		tmux kill-session -t "0"
	fi
}

restore_window_properties() {
	local window_name
	\grep '^window' "$(resurrect_file)" |
		while IFS=$d read -r line_type session_name window_number window_name window_active window_flags window_layout automatic_rename; do
			tmux select-layout -t "=${session_name}:${window_number}" "$window_layout"

			# Below steps are properly handling window names and automatic-rename
			# option. `rename-window` is an extra command in some scenarios, but we
			# opted for always doing it to keep the code simple.
			window_name="$(remove_first_char "$window_name")"
			tmux rename-window -t "=${session_name}:${window_number}" "$window_name"
			if [ "${automatic_rename}" = ":" ]; then
				tmux set-option -u -t "=${session_name}:${window_number}" automatic-rename
			else
				tmux set-option -t "=${session_name}:${window_number}" automatic-rename "$automatic_rename"
			fi
		done
}

restore_all_pane_processes() {
	if restore_pane_processes_enabled; then
		local pane_full_command
		awk 'BEGIN { FS="\t"; OFS="\t" } /^pane/ && $11 !~ "^:$" { print $2, $3, $6, $8, $11; }' "$(resurrect_file)" |
			while IFS=$d read -r session_name window_number pane_index dir pane_full_command; do
				dir="$(unescape_dir "$dir")"
				pane_full_command="$(remove_first_char "$pane_full_command")"
				restore_pane_process "$pane_full_command" "$session_name" "$window_number" "$pane_index" "$dir"
			done
	fi
}

restore_active_pane_for_each_window() {
	awk 'BEGIN { FS="\t"; OFS="\t" } /^pane/ && $9 == 1 { print $2, $3, $6; }' "$(resurrect_file)" |
		while IFS=$d read -r session_name window_number active_pane; do
			if is_single_session_restore; then
				tmux select-pane -t "=${session_name}:${window_number}.${active_pane}"
			else
				tmux switch-client -t "=${session_name}:${window_number}"
				tmux select-pane -t "$active_pane"
			fi
		done
}

restore_zoomed_windows() {
	awk 'BEGIN { FS="\t"; OFS="\t" } /^pane/ && $5 ~ /Z/ && $9 == 1 { print $2, $3; }' "$(resurrect_file)" |
		while IFS=$d read -r session_name window_number; do
			tmux resize-pane -t "=${session_name}:${window_number}" -Z
		done
}

restore_grouped_sessions() {
	while read -r line; do
		if is_line_type "grouped_session" "$line"; then
			restore_grouped_session "$line"
			restore_active_and_alternate_windows_for_grouped_sessions "$line"
		fi
	done < "$(resurrect_file)"
}

restore_active_and_alternate_windows() {
	awk 'BEGIN { FS="\t"; OFS="\t" } /^window/ && $6 ~ /[*-]/ { print $2, $5, $3; }' "$(resurrect_file)" |
		sort -u |
		while IFS=$d read -r session_name active_window window_number; do
			if is_single_session_restore; then
				tmux select-window -t "=${session_name}:${window_number}"
			else
				tmux switch-client -t "=${session_name}:${window_number}"
			fi
		done
}

restore_active_and_alternate_sessions() {
	while read -r line; do
		if is_line_type "state" "$line"; then
			restore_state "$line"
		fi
	done < "$(resurrect_file)"
}

# A cleanup that happens after 'restore_all_panes' seems to fix fish shell
# users' restore problems.
cleanup_restored_pane_contents() {
	if is_restoring_pane_contents; then
		rm "$(pane_contents_dir "restore")"/*
	fi
}

_RESTORE_MARKER=""

mark_restore_started() {
	local runtime_dir="$(resurrect_runtime_dir)"
	mkdir -p "${runtime_dir}/restoring"
	_RESTORE_MARKER="${runtime_dir}/restoring/$$"
	: > "$_RESTORE_MARKER"
	trap 'mark_restore_finished' EXIT
}

mark_restore_finished() {
	local runtime_dir="$(resurrect_runtime_dir)"
	[ -n "$_RESTORE_MARKER" ] && rm -f "$_RESTORE_MARKER"
	mkdir -p "$runtime_dir"
	date +%s > "${runtime_dir}/last_restore"
}

main() {
	if is_single_session_restore; then
		full_restore_running && exit 0
		if supported_tmux_version_ok && prepare_single_session_restore; then
			mark_restore_started
			if ! is_quiet_mode; then
				start_spinner "Restoring..." "Tmux restore complete!"
			fi
			restore_all_panes
			restore_window_properties >/dev/null 2>&1
			restore_all_pane_processes
			restore_active_pane_for_each_window
			restore_zoomed_windows
			restore_active_and_alternate_windows
			cleanup_restored_pane_contents
			if ! is_quiet_mode; then
				stop_spinner
				display_message "Tmux restore complete!"
			fi
		fi
	elif supported_tmux_version_ok && check_saved_session_exists; then
		mark_restore_started
		if ! is_quiet_mode; then
			start_spinner "Restoring..." "Tmux restore complete!"
		fi
		execute_hook "pre-restore-all"
		restore_all_panes
		handle_session_0
		restore_window_properties >/dev/null 2>&1
		execute_hook "pre-restore-pane-processes"
		restore_all_pane_processes
		# below functions restore exact cursor positions
		restore_active_pane_for_each_window
		restore_zoomed_windows
		restore_grouped_sessions  # also restores active and alt windows for grouped sessions
		restore_active_and_alternate_windows
		restore_active_and_alternate_sessions
		cleanup_restored_pane_contents
		execute_hook "post-restore-all"
		if ! is_quiet_mode; then
			stop_spinner
			display_message "Tmux restore complete!"
		fi
	fi
}
main
