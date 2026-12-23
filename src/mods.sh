#!/usr/bin/env bash
## TheQuestie mod script
## Licensed under MIT
##
##	curl -fsSL <url> | bash
##	curl -fsSL <url> | bash -s -- --game com.some.game --mod ./libmymod.so
##
## Not responsible if you get BANNED

set -uo pipefail

VERSION="2.0.0"
REPO="https://github.com/kremadev/TheQuestie"
BASE_URL="${TQ_BASE_URL:-https://skibidisigma.de/github}"
GTAG="com.AnotherAxiom.GorillaTag"
GTAG_MOD="libgtag-mods.so"
BACKUPS="/data/adb/thequestie"
LOG_FILE="${TQ_LOG:-${HOME:-/data/local/tmp}/thequestie.log}"

# Fill these in with `sha256sum file.so` to refuse tampered downloads.
SHA_LIBMAIN=""
SHA_LIBSL2=""
SHA_GTAG_MOD=""

GAME=""
MODS=()
ACTION="install"
LAUNCH=0
DRY=0
STEP=0
STEPS=6
TMP=""

# ---------------------------------------------------------------- logging

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
	R=$'\e[0m' B=$'\e[1m' DIM=$'\e[2m' RED=$'\e[31m' GRN=$'\e[32m' YEL=$'\e[33m' BLU=$'\e[34m' MAG=$'\e[35m'
else
	R="" B="" DIM="" RED="" GRN="" YEL="" BLU="" MAG=""
fi

log() {	# color, icon, label, message
	local now
	now=$(date +%H:%M:%S)
	printf '%s%s%s  %s%s %-4s%s  %s\n' "$DIM" "$now" "$R" "$1$B" "$2" "$3" "$R" "$4"
	printf '%s [%s] %s\n' "$now" "$3" "$4" >>"$LOG_FILE" 2>/dev/null
}
info() { log "$BLU" "•" "INFO" "$*"; }
good() {
	# in a dry run the backup and install steps only list commands
	[ "$DRY" -eq 1 ] && { [ "$STEP" -eq 4 ] || [ "$STEP" -eq 5 ]; } && return 0
	log "$GRN" "✓" "GOOD" "$*"
}
note() { log "$YEL" "!" "NOTE" "$*"; }
bad() { log "$RED" "✗" "BAD" "$*" >&2; }
die() {
	bad "$1"
	shift
	local hint
	for hint in "$@"; do
		note "$hint"
	done
	info "Log saved to $LOG_FILE"
	exit 1
}
step() {
	STEP=$((STEP + 1))
	printf '\n%s[%d/%d]%s %s%s%s\n' "$MAG$B" "$STEP" "$STEPS" "$R" "$B" "$*" "$R"
	printf -- '--- %s\n' "$*" >>"$LOG_FILE" 2>/dev/null
}

banner() {
	printf '%s' "$MAG$B"
	cat <<'ART'

  ╔══════════════════════════════════════╗
  ║   T H E   Q U E S T I E              ║
  ║   mods for rooted Quests             ║
  ╚══════════════════════════════════════╝
ART
	printf '%s  v%s  %s%s\n\n' "$R$DIM" "$VERSION" "$REPO" "$R"
	note "Problems? Message me on Discord: @kremadev"
	note "If you get BANNED, I am NOT responsible."
}

usage() {
	cat <<USAGE
usage: thequestie.sh [GAME] [MOD...] [options]

  -g, --game PKG     game to mod (default: $GTAG)
  -m, --mod SO       .so file or https link, can be used more than once
  -l, --launch       start the game afterwards
  -n, --dry-run      show what would happen, change nothing
      --status       show what is installed
      --uninstall    put the original game back and remove the mods
      --logs         show the mod loader's live logs
  -h, --help         this text
  -V, --version      print the version
USAGE
}

# ---------------------------------------------------------------- helpers

# stdin is closed on purpose: with "curl | bash", su would eat the rest of the script
as_root() { su -c "$1" </dev/null; }

change() {	# as_root, unless this is a dry run
	if [ "$DRY" -eq 1 ]; then
		info "would run: $1"
		return 0
	fi
	as_root "$1"
}

need_value() { [ "$1" -ge 2 ] || die "$2 needs a value" "See --help"; }

parse_args() {
	while [ $# -gt 0 ]; do
		case $1 in
			-g | --game) need_value $# "$1"; GAME=$2; shift ;;
			-m | --mod) need_value $# "$1"; MODS+=("$2"); shift ;;
			-l | --launch) LAUNCH=1 ;;
			-n | --dry-run) DRY=1 ;;
			--status) ACTION="status" ;;
			--uninstall) ACTION="uninstall" ;;
			--logs) ACTION="logs" ;;
			-h | --help) usage; exit 0 ;;
			-V | --version) echo "$VERSION"; exit 0 ;;
			-*) die "Unknown option: $1" "See --help" ;;
			*) if [ -z "$GAME" ]; then GAME=$1; else MODS+=("$1"); fi ;;
		esac
		shift
	done
	if [ -z "$GAME" ]; then
		note "No game given, defaulting to Gorilla Tag"
		GAME=$GTAG
	fi
	# this ends up in root commands, so only allow real package names
	[[ $GAME =~ ^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$ ]] || die "Not a package name: $GAME" "It should look like $GTAG"
	DATA_DIR="/data/data/$GAME"
	MODLOADER="$DATA_DIR/Modloader"
}

check_device() {
	command -v su >/dev/null 2>&1 || die "su not found, this Quest is not rooted" "More info: $REPO"
	[ "$(as_root 'id -u' 2>/dev/null)" = "0" ] || die "su exists, but root was denied" "Allow root for this terminal in your root manager"
	good "Root works"
	info "Device: $(as_root 'getprop ro.product.model' 2>/dev/null), Android $(as_root 'getprop ro.build.version.release' 2>/dev/null)"
}

find_game() {
	local apk
	apk=$(as_root "pm path $GAME" 2>/dev/null | sed -n 's/^package:\(.*\/base\.apk\)$/\1/p' | head -n 1)
	[ -n "$apk" ] || die "$GAME is not installed" "List your games with: su -c 'pm list packages -3'"
	APP_DIR=${apk%/base.apk}
	LIBMAIN="$APP_DIR/lib/arm64/libmain.so"
	BACKUP="$BACKUPS/$GAME/$(basename "$APP_DIR")"	# changes on every game update
	as_root "[ -f '$LIBMAIN' ]" || die "No unpacked libmain.so in this game" "It keeps its libraries inside the APK or isn't a Unity game, so this method can't mod it"
	as_root "[ -d '$DATA_DIR' ]" || die "Can't see $DATA_DIR" "Start the game once, or set your root manager's mount namespace to global"
	good "Found $GAME"
	info "Version: $(as_root "dumpsys package $GAME" 2>/dev/null | sed -n 's/.*versionName=//p' | head -n 1)"
}

is_patched() { as_root "grep -q 'libmain - patched' '$1'"; }

check_so() {	# must be a 64-bit ARM library, not an HTML error page
	local hex
	hex=$(od -An -tx1 -N20 "$1" 2>/dev/null | tr -d ' \n')
	[ "${hex:0:10}" = "7f454c4602" ] && [ "${hex:36:4}" = "b700" ]
}

check_sha() {	# file, expected
	[ -n "$2" ] || return 0
	[ "$(sha256sum "$1" | cut -d' ' -f1)" = "$2" ]
}

download() {	# url, output, sha256
	local name
	name=$(basename "$2")
	info "Downloading $name"
	curl -fsSL --retry 3 --connect-timeout 15 -o "$2" "$1" || die "Download failed: $1" "Check your internet and run it again"
	check_so "$2" || die "$name is not an arm64 library" "The server sent something else"
	check_sha "$2" "${3:-}" || die "$name has the wrong checksum, not installing it"
	good "$name ($(($(wc -c <"$2") / 1024)) KB)"
}

fetch_mods() {
	local mod name
	mkdir -p "$TMP/mods"
	if [ "${#MODS[@]}" -eq 0 ]; then
		[ "$GAME" = "$GTAG" ] || die "No mod given" "The default mod only works in Gorilla Tag, so pass yours with --mod"
		note "No mod given, using the default Gorilla Tag mods"
		download "$BASE_URL/$GTAG_MOD" "$TMP/mods/$GTAG_MOD" "$SHA_GTAG_MOD"
		return
	fi
	for mod in "${MODS[@]}"; do
		name=$(basename "${mod%%\?*}")
		[[ $name =~ ^[A-Za-z0-9_][A-Za-z0-9._+-]*\.so$ ]] || die "Bad mod name: $name" "It has to end in .so, with no spaces"
		case $mod in
			https://*) download "$mod" "$TMP/mods/$name" ;;
			http://*) die "Refusing plain http: $mod" "Use https, this code runs inside your game" ;;
			*)
				[ -f "$mod" ] || die "Mod not found: $mod"
				check_so "$mod" || die "$name is not an arm64 library"
				cp "$mod" "$TMP/mods/$name" || die "Could not read $mod"
				good "$name (local file)"
				;;
		esac
	done
}

# ---------------------------------------------------------------- actions

backup_game() {
	if as_root "[ -f '$BACKUP/libmain.so' ]"; then
		good "Backup already exists"
	elif is_patched "$LIBMAIN"; then
		note "libmain.so is already modded, so there is no original to back up"
		note "To undo this one you would have to reinstall the game"
	else
		change "rm -rf '$BACKUPS/$GAME' && mkdir -p '$BACKUP' && cp '$LIBMAIN' '$BACKUP/libmain.so' && cmp '$LIBMAIN' '$BACKUP/libmain.so'" || die "Backup failed, nothing was changed"
		good "Backed up the original libmain.so"
	fi
}

install_files() {
	local so
	change "am force-stop $GAME" || note "Could not stop the game"
	change "mkdir -p '$MODLOADER/early_mods' '$MODLOADER/mods' '$MODLOADER/libs'" || die "Could not create $MODLOADER"
	change "cp '$TMP/libsl2.so' '$MODLOADER/libsl2.so'" || die "Could not install libsl2.so"
	good "Mod loader installed"
	for so in "$TMP"/mods/*.so; do
		change "cp '$so' '$MODLOADER/early_mods/'" || die "Could not install $(basename "$so")"
		good "Installed $(basename "$so")"
	done
	# root made these files, so give them the game's owner and SELinux label or it can't read them
	change "chown -R \"\$(stat -c %u:%g '$DATA_DIR')\" '$MODLOADER' && chcon -R \"\$(stat -c %C '$DATA_DIR')\" '$MODLOADER'" || die "Could not give the mods to the game"
	good "Mods belong to the game now"
	# mods may still keep configs on /sdcard, which normal games are not allowed to do
	if change "appops set $GAME MANAGE_EXTERNAL_STORAGE allow"; then
		good "Storage access allowed"
	else
		note "Could not allow storage access, the game may ask for it"
	fi
	# cat keeps the file's owner, mode and SELinux label. This goes last, so a
	# failure earlier leaves the game untouched.
	if ! change "cat '$TMP/libmain.so' > '$LIBMAIN' && cmp '$TMP/libmain.so' '$LIBMAIN'"; then
		as_root "[ -f '$BACKUP/libmain.so' ] && cat '$BACKUP/libmain.so' > '$LIBMAIN'" && note "Put the original back"
		die "Could not patch libmain.so"
	fi
	good "Patched libmain.so"
}

launch_game() {
	info "Starting $GAME"
	change "monkey -p $GAME -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1" || note "Could not start it, open it yourself"
}

do_install() {
	step "Checking your Quest"
	check_device
	step "Finding the game"
	find_game
	step "Downloading"
	command -v curl >/dev/null 2>&1 || die "curl is missing" "On Termux: pkg install curl"
	TMP=$(mktemp -d) || die "Could not make a temp folder"
	trap 'rm -rf "$TMP"' EXIT
	trap 'exit 130' INT TERM
	download "$BASE_URL/libmain.so" "$TMP/libmain.so" "$SHA_LIBMAIN"
	download "$BASE_URL/libsl2.so" "$TMP/libsl2.so" "$SHA_LIBSL2"
	fetch_mods
	step "Backing up"
	backup_game
	step "Installing"
	install_files
	step "Done"
	if [ "$DRY" -eq 1 ]; then
		good "Dry run finished, nothing was changed"
		return
	fi
	good "Mods are installed!"
	note "Game updates remove the mods, so run this again after one"
	info "Undo everything: --uninstall    Not working? --logs"
	info "Log saved to $LOG_FILE"
	[ "$LAUNCH" -eq 0 ] || launch_game
}

do_uninstall() {
	STEPS=3
	step "Checking your Quest"
	check_device
	step "Finding the game"
	find_game
	step "Uninstalling"
	if as_root "[ -f '$BACKUP/libmain.so' ]"; then
		change "am force-stop $GAME" || note "Could not stop the game"
		change "cat '$BACKUP/libmain.so' > '$LIBMAIN' && cmp '$BACKUP/libmain.so' '$LIBMAIN'" || die "Could not restore libmain.so" "The backup is still in $BACKUP"
		good "Original libmain.so is back"
	elif is_patched "$LIBMAIN"; then
		die "The game is modded, but there is no backup" "Reinstall the game to get the original back"
	else
		good "libmain.so is already the original"
	fi
	change "rm -rf '$MODLOADER' '$BACKUPS/$GAME'" || die "Could not remove $MODLOADER"
	change "appops set $GAME MANAGE_EXTERNAL_STORAGE default" || note "Could not reset storage access"
	good "Mods removed"
}

do_status() {
	local mods mod
	STEPS=2
	step "Finding the game"
	check_device
	find_game
	step "Status"
	if is_patched "$LIBMAIN"; then good "libmain.so: patched"; else note "libmain.so: original"; fi
	if as_root "[ -f '$MODLOADER/libsl2.so' ]"; then good "Mod loader: installed"; else note "Mod loader: missing"; fi
	if as_root "[ -f '$BACKUP/libmain.so' ]"; then good "Backup: yes"; else note "Backup: none"; fi
	mods=$(as_root "ls '$MODLOADER/early_mods' '$MODLOADER/mods'" 2>/dev/null | grep '\.so$')
	[ -n "$mods" ] || note "No mods installed"
	for mod in $mods; do
		good "Mod: $mod"
	done
}

do_logs() {
	STEPS=1
	step "Live logs, Ctrl+C to stop"
	check_device
	as_root "logcat -v time" | grep --line-buffered -iE 'libmain - patched|scotland2|libsl2'
}

# Everything runs from here, so a half-finished download does nothing at all.
main() {
	: >"$LOG_FILE" 2>/dev/null || LOG_FILE=/dev/null
	parse_args "$@"
	banner
	[ "$DRY" -eq 0 ] || note "Dry run: nothing will be changed"
	"do_$ACTION"
}

main "$@"
