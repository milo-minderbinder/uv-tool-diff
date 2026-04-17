#!/usr/bin/env bash

set -o errexit -o errtrace -o noclobber -o nounset -o pipefail

trap 'e=$?; if [ "$e" -ne "0" ]; then printf "LINE %s: exit %s <- %s%s\\n" "$BASH_LINENO" "$e" "${BASH_COMMAND}" "$(printf " <- %s" "${FUNCNAME[@]:-main}")" 1>&2; fi' EXIT

PROGNAME="${0##*/}"
VERBOSITY="${VERBOSITY:-}"

_log_msg() {
	local level
	local ansi_escapes

	if [ "$#" -eq "0" ]; then
		_log_msg error "${FUNCNAME[0]} requires at least one argument"
		return 1
	elif [ "$#" -eq "1" ]; then
		printf '%s\n' "$1" 1>&2
		return 0
	fi

	case "$(tr '[:lower:]' '[:upper:]' <<<"$1")" in
	DEBUG)
		if [ -z "${VERBOSITY:-}" ] || [ "${#VERBOSITY}" -lt "3" ]; then
			return 0
		fi
		level='DEBUG'
		ansi_escapes="$(tput setaf 2)"
		;;
	INFO)
		if [ -z "${VERBOSITY:-}" ] || [ "${#VERBOSITY}" -lt "1" ]; then
			return 0
		fi
		level='INFO'
		ansi_escapes="$(tput setaf 2)"
		;;
	WARN*)
		level='WARN'
		ansi_escapes="$(tput setaf 3)"
		;;
	ERROR)
		level='ERROR'
		ansi_escapes="$(tput setaf 0)$(tput setab 1)"
		;;
	*)
		level="$1"
		ansi_escapes=''
		if [ "$#" -gt "2" ]; then
			ansi_escapes="$2"
			shift
		fi
		;;
	esac
	shift

	if [ -z "$level" ]; then
		for msg in "$@"; do
			printf '%s%s%s\n' "${ansi_escapes:-}" "$msg" "${ansi_escapes:+$(tput sgr0)}" 1>&2
		done
	else
		printf '%s%s%s: ' "${ansi_escapes:-}" "$level" "${ansi_escapes:+$(tput sgr0)}" 1>&2
		printf '%s\n' "$@" |
			sed "$(printf '2,$s/^/%*s/' "$((${#level} + 2))" '')" 1>&2
	fi
}

log_debug() {
	_log_msg debug "$@"
}

log_info() {
	_log_msg info "$@"
}

log_warn() {
	_log_msg warn "$@"
}

log_error() {
	_log_msg error "$@"
}

log_verbose() {
	if [ -n "${VERBOSITY:-}" ] && [ "${#VERBOSITY}" -ge "2" ]; then
		log_info "$@"
	fi
}

get_context() {
	local line
	local subroutine
	local filename
	line="$1"
	subroutine='call'
	if [ "$#" -eq "2" ]; then
		filename="$2"
	elif [ "$#" -eq "3" ]; then
		subroutine="$2"
		filename="$3"
	else
		log_error 'incorrect number of arguments!'
		exit 1
	fi
	printf '%s%s on line %d of %s:%s\n' "$(tput setaf 1)" "$subroutine" "$line" "$filename" "$(tput sgr0)"
	awk 'NR>L-4 && NR<L+4 { printf "%-5d%3s%s\n",NR,(NR==L?">>>":""),$0 }' L="$line" "$filename"
}

log_stack_trace() {
	local last_exit=$?
	local depth
	local call_info
	if [ "$last_exit" -ne "0" ]; then
		declare -i depth="${1:-$((${#FUNCNAME[@]} - 2))}"
		while [ "$depth" -ge "0" ] && call_info=($(caller "$depth" 2>/dev/null)); do
			log_error "$(get_context "${call_info[0]}" "${call_info[1]}" "${call_info[*]:2}")"
			((depth -= 1))
		done
		call_info=($(caller 0))
		log_error "$(printf '%s(%d): %s -> exit %d\n' "${call_info[*]:2}" "${call_info[0]}" "${call_info[1]}" "$last_exit")"
	fi
}

append_trap() {
	local trap_cmd
	local trap_sig
	local old_trap_cmd

	trap_cmd="$1"
	trap_sig="$2"

	old_trap_cmd="$(trap -p "$trap_sig" | sed -E -e "s/^[^'\"]*['\"]//" -e "s/['\"][[:space:]]*${trap_sig}\$//")"
	if [[ -n "$old_trap_cmd" ]]; then
		trap_cmd="$old_trap_cmd; $trap_cmd"
	fi
	trap "$trap_cmd" "$trap_sig"
}

trap 'log_stack_trace' EXIT

get_script_dir() {
	## resolve the directory of the given script
	# example:
	# 	SCRIPTDIR="$(get_script_dir "${BASH_SOURCE[0]}")"
	SOURCE="${1}"
	#SOURCE="${BASH_SOURCE[0]}"
	while [ -h "$SOURCE" ]; do # resolve $SOURCE until the file is no longer a symlink
		SCRIPTDIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
		SOURCE="$(readlink "$SOURCE")"
		[[ $SOURCE != /* ]] && SOURCE="$SCRIPTDIR/$SOURCE" # if $SOURCE was a relative symlink, we need to resolve it relative to the path where the symlink file was located
	done
	SCRIPTDIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
	printf '%s\n' "${SCRIPTDIR}"
}

print_heading() {
	local w
	w="${2:-80}"
	printf '%*s\n' "$w" '' | sed 's/ /-/g'
	printf '%*s\n' "$(((w / 2) + ${#1} / 2))" "$1"
	printf '%*s\n' "$w" '' | sed 's/ /-/g'
}

uv_tools() {
	local uv_tool_python
	while IFS= read -r -d $'\0'; do
		uv_tool_python="$REPLY/bin/python"
		if [ -f "$uv_tool_python" ] && [ -x "$uv_tool_python" ]; then
			printf '%s\0' "$(basename "$REPLY")"
		fi
	done < <(find "$(uv tool dir)/" -mindepth 1 -maxdepth 1 -type d -print0)
}

uv_tool_info() {
	local uv_tool_dir

	uv_tool_dir="$(uv tool dir)"
	log_debug "listing packages for tools in UV_TOOL_DIR: $uv_tool_dir"

	while IFS= read -r -d $'\0'; do
		uv pip list \
			--python "${uv_tool_dir}/${REPLY}/bin/python" \
			--strict \
			--format json \
			"$@" |
			jq \
				--compact-output \
				--arg base_dir "${uv_tool_dir}/${REPLY}" \
				--arg name "$REPLY" '
				{
					$name: {
						$name,
						$base_dir,
						"python": ($base_dir + "/bin/python"),
						packages: .
					}
				}
				'
	done < <(uv_tools) |
		jq --slurp 'add'
}

main() {
	local OLD_VERBOSITY
	local OPTIND
	local OPTARG
	local func_name
	local main_usage
	local additive_opts
	local provided_opts

	local verbosity
	local tool_dir

	verbosity=()
	tool_dir="$(uv tool dir)"

	func_name="${0##*/}"

	main_usage() {
		cat <<EOF | sed 's/^\t\t//' >&2
		NAME
			${func_name} -- CLI utility for diffing uv tool info from a backup.

		SYNOPSIS
			${func_name} [-hv] [-t <tool_dir>] <backup_dir> [<package>...]

		DESCRIPTION
			uv-config-diff is a CLI utility for diffing uv tool info from a
			backup.

			The options are as follows:

			-h	print this help and exit

			-v	increase verbosity
				(may be given more than once)
				(default: ['v'])

			-t <tool_dir>
				uv tool directory
				(default: $(uv tool dir))

			Positional Arguments:

			<backup_dir>
				path to backup of uv tool directory

			<package>
				(optional) specific package name(s) to compare (default: all)


EOF
	}

	additive_opts=("v")

	# tracks which options have been provided
	provided_opts=()
	while getopts ':hvt:' opt; do
		if
			! grep --quiet --fixed-strings --line-regexp --regexp="$opt" <(printf '%s\n' "${additive_opts[@]:-}") &&
				grep --quiet --fixed-strings --line-regexp --regexp="$opt" <(printf '%s\n' "${provided_opts[@]:-}")
		then
			main_usage
			log_error "option cannot be given more than once: $opt"
			exit 1
		fi

		case "$opt" in
		h)
			main_usage
			exit 0
			;;
		v)
			verbosity+=("v")
			;;
		t)
			tool_dir="$OPTARG"
			;;
		':')
			main_usage
			log_error "option requires an argument value: ${OPTARG}"
			exit 1
			;;
		'?')
			main_usage
			log_error "unknown option: ${OPTARG}"
			exit 1
			;;
		*)
			main_usage
			log_error "CLI error due to unhandled option: opt='$opt'\tOPTARG='$OPTARG'"
			exit 1
			;;
		esac
		provided_opts+=("$opt")
	done
	shift $((OPTIND - 1))

	OLD_VERBOSITY="${VERBOSITY:-}"
	VERBOSITY="$(printf '%s' "${verbosity[@]:-}")"

	if [ "${#verbosity[@]}" -eq "0" ]; then
		verbosity=("v")
	fi

	if [ "$#" -lt "1" ]; then
		main_usage
		log_error "at least 1 positional argument(s) needed but got only $#:" "$@"
		exit 1
	fi

	log_debug "verbosity:" "${verbosity[@]:-}"
	log_debug "tool_dir: ${tool_dir:-}"
	if [[ "$#" -gt "0" ]]; then
		log_debug "positional args:" "$@"
	else
		log_debug 'no positional args given'
	fi

	local backup_tool_dir
	local tool_info
	local backup_tool_info

	tool_dir="$(realpath "$tool_dir")"
	backup_tool_dir="$(realpath "$1")"
	shift

	tool_info="$(
		UV_TOOL_DIR="$tool_dir" uv_tool_info "$@" |
			jq 'map_values(del(.base_dir, .python))'
	)"
	backup_tool_info="$(
		UV_TOOL_DIR="$backup_tool_dir" uv_tool_info "$@" |
			jq 'map_values(del(.base_dir, .python))'
	)"
	if ! diff --brief <(cat <<<"$backup_tool_info") <(cat <<<"$tool_info"); then
		vimdiff <(cat <<<"$backup_tool_info") <(cat <<<"$tool_info")
	fi

	while IFS= read -r; do
		print_heading "$REPLY: tool config changes" 1>&2
		if [ -d "$backup_tool_dir/$REPLY" ] && [ -d "$tool_dir/$REPLY" ]; then
			for config_file in 'uv-receipt.toml' 'pyvenv.cfg'; do
				if [ -f "$backup_tool_dir/$REPLY/$config_file" ] && [ -f "$tool_dir/$REPLY/$config_file" ]; then
					diff -u "$backup_tool_dir/$REPLY/$config_file" "$tool_dir/$REPLY/$config_file" || true
				elif [ -f "$backup_tool_dir/$REPLY/$config_file" ]; then
					printf 'only in backup tool dir: %s\n' "$backup_tool_dir/$REPLY/$config_file" 1>&2
				else
					printf 'missing from backup tool dir: %s\n' "$tool_dir/$REPLY/$config_file" 1>&2
				fi
			done
		elif [ -d "$backup_tool_dir/$REPLY" ]; then
			printf 'only in backup tool dir: %s\n' "$backup_tool_dir/$REPLY" 1>&2
		else
			printf 'missing from backup tool dir: %s\n' "$tool_dir/$REPLY" 1>&2
		fi
	done < <(
		jq \
			--null-input \
			--raw-output \
			--argjson tool_info "$tool_info" \
			--argjson backup_tool_info "$backup_tool_info" \
			'[$tool_info, $backup_tool_info] | map(keys) | add | sort | unique | .[]'
	)

	VERBOSITY="${OLD_VERBOSITY:-}"
}

main "$@"
