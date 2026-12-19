#!/bin/bash
# Per-environment settings: the Wine desktop, MSync, access to the user's real
# folders, and the Windows version a prefix reports.
#
# Sourced by bin/gamebeyond; not run on its own.
#
# There are no renderer controls. GameBeyondEngine resolves its own builtin
# DLLs, and the D3DMetal/DXMT/DXVK/D9VK payloads those controls installed only
# ever existed inside the legacy wrapper bundle. Selectable DXVK returns as a
# GameBeyondEngine feature once its loaded modules are verified end to end.

# Wine fixes the virtual desktop's size when it starts, so a change here only
# takes effect on the next launch. Steam's login dialog can place itself at
# unusable coordinates without a desktop, which is why one is used at all.
current_desktop() {
  local flags
  flags=$(plutil -extract 'Program Flags' raw "$PLIST" 2>/dev/null) || return 0
  [[ "$flags" == *"/desktop="* ]] || { printf 'off\n'; return 0; }
  printf '%s\n' "${flags#*/desktop=GameBeyond,}" | cut -d' ' -f1
}
set_desktop() {
  local size="$1" executable windows_path='' extras
  require_wrapper
  require_stopped
  executable=$(current_launch_executable)
  # none chosen yet: the desktop alone, not the base's Steam
  [[ -z "$executable" ]] || windows_path=" \"C:\\${executable//\//\\}\""
  extras=$(client_launch_flags "$ENV_ID")
  case "$size" in
    off)
      plutil -replace 'Program Name and Path' -string "/$executable" "$PLIST"
      plutil -replace 'Program Flags' -string "$extras" "$PLIST"
      printf 'Virtual desktop disabled. Windows programs use native macOS windows;\n'
      printf 'if its login dialog lands off-screen, set a size again.\n'
      return
      ;;
    [0-9]*x[0-9]*)
      [[ "$size" =~ ^[0-9]{3,5}x[0-9]{3,5}$ ]] || die "invalid desktop size: $size"
      ;;
    *) die 'desktop takes WIDTHxHEIGHT or off' ;;
  esac
  plutil -replace 'Program Name and Path' -string '/windows/explorer.exe' "$PLIST"
  plutil -replace 'Program Flags' -string \
    "/desktop=GameBeyond,$size$windows_path${extras:+ $extras}" "$PLIST"
  printf 'Virtual desktop set to %s; restart the environment to apply it.\n' "$size"
}

# MSync is always on; `msync off` is for troubleshooting from the command line
# only. Its own key, so an off left by the app's old switch (WINEMSYNC) is not.
msync_enabled() {
  [[ "$(plutil -extract 'GameBeyond MSync' raw "$PLIST" 2>/dev/null)" != off ]]
}

set_msync() {
  require_wrapper
  require_stopped
  case "$1" in
    on) plutil -remove 'GameBeyond MSync' "$PLIST" 2>/dev/null || true ;;
    off) plutil -replace 'GameBeyond MSync' -string off "$PLIST" ;;
    *) die 'msync must be on or off' ;;
  esac
  printf 'MSync set to %s; restart the environment to apply it.\n' "$1"
}

# Wine points the Windows profile's Desktop, Documents, Downloads, Music,
# Pictures and Movies at the real ones when it creates a prefix. Every tool
# launch then touches folders macOS protects, so it prompts for access — for
# something as ordinary as opening Task Manager. Off keeps the profile inside
# the prefix, which also stops a Windows program reading the whole home folder.
#
# This is applied to the prefix, not to a property list. The legacy wrapper had
# `Symlink …` keys its own launcher read; GameBeyondEngine reads nothing of the
# sort, so writing them reported "off" while the home folder stayed exposed.
#
# Windows folder : the real one beneath $HOME. Wine calls it Videos, macOS
# calls it Movies.
PROFILE_FOLDERS=(
  'Desktop:Desktop'
  'Documents:Documents'
  'Downloads:Downloads'
  'Music:Music'
  'Pictures:Pictures'
  'Videos:Movies'
  'Templates:Templates'
)

# Every real user profile in the prefix. Wine keeps aliases for the account
# under several names, all symlinks to one directory, so only real ones count;
# Public is shared and holds nothing of the user's.
profile_directories() {
  local users="$WRAPPER/Contents/SharedSupport/prefix/drive_c/users" path
  [[ -d "$users" ]] || return 0
  for path in "$users"/*; do
    [[ -d "$path" && ! -L "$path" ]] || continue
    [[ "$(basename "$path")" != Public ]] || continue
    printf '%s\n' "$path"
  done
}

# True when the link at $1 resolves outside the environment's own prefix, which
# is what actually exposes a real folder to a Windows program.
links_outside_prefix() {
  local target="$1" prefix resolved
  [[ -L "$target" ]] || return 1
  prefix=$(cd "$WRAPPER/Contents/SharedSupport/prefix" 2>/dev/null && pwd -P) || return 1
  resolved=$(cd -P "$target" 2>/dev/null && pwd -P) || return 1
  [[ "$resolved" != "$prefix" && "$resolved" != "$prefix"/* ]]
}

# Wine also maps Z: at /, which reaches every folder the links above would and
# more: a file dialog or a drive scan walking into ~/Documents is what raised
# macOS's access prompts with the profile already closed. Off drops it too.
# Installers from outside the environment get their own folder as a drive
# instead (map_installer_drive), and winetricks gets Z: back while it runs.
root_drive() {
  printf '%s\n' "$WRAPPER/Contents/SharedSupport/prefix/dosdevices/z:"
}

apply_root_drive() {
  local link
  link=$(root_drive)
  [[ -d "$(dirname "$link")" ]] || return 0
  if [[ "$1" == off ]]; then
    # Only Wine's own mapping of /; a drive someone pointed elsewhere stays.
    [[ -L "$link" && "$(readlink "$link")" == / ]] && rm -f "$link"
  elif [[ ! -e "$link" && ! -L "$link" ]]; then
    ln -s / "$link"
  fi
  return 0
}

# macOS's fonts as a drive of their own. Wine lists every font it finds in the
# registry by its path; without Z: that path has no drive (\??\unix\...),
# and a .NET (WPF) window stops with "Invalid URI" the first time it draws
# text. As F: they read F:\Supplemental\Arial.ttf, and nothing else of the Mac
# is exposed. A drive someone pointed elsewhere stays.
FONT_DRIVE='f:'
FONT_FOLDER='/System/Library/Fonts'

apply_font_drive() {
  local link="$WRAPPER/Contents/SharedSupport/prefix/dosdevices/$FONT_DRIVE"
  [[ -d "$(dirname "$link")" && -d "$FONT_FOLDER" ]] || return 0
  [[ -e "$link" || -L "$link" ]] || ln -s "$FONT_FOLDER" "$link"
  return 0
}

apply_prefix_home_access() {
  local mode="$1" profile entry target host
  apply_root_drive "$mode"
  while IFS= read -r profile; do
    for entry in "${PROFILE_FOLDERS[@]}"; do
      target="$profile/${entry%%:*}"
      host="$HOME/${entry#*:}"
      if [[ "$mode" == off ]]; then
        links_outside_prefix "$target" || continue
        # Only the link goes; the real folder and its files are untouched.
        rm -f "$target"
        mkdir -p "$target"
      else
        [[ -d "$host" ]] || continue
        links_outside_prefix "$target" && continue
        if [[ -e "$target" || -L "$target" ]]; then
          # Never hide files the prefix already holds: an empty placeholder can
          # become a link, anything with contents in it stays as it is.
          rmdir "$target" 2>/dev/null || continue
        fi
        ln -sfn "$host" "$target"
      fi
    done
  done < <(profile_directories)
}

set_home_access() {
  local mode="$1"
  require_wrapper
  require_stopped
  case "$mode" in
    on|off) ;;
    *) die 'home-access must be on or off' ;;
  esac
  apply_prefix_home_access "$mode"
  printf 'Access to your home folders is %s.\n' "$mode"
  [[ "$mode" == off ]] &&
    printf 'Windows programs now see only the folders inside the prefix.\n'
  return 0
}

# What the prefix is really doing. There is nowhere else to ask.
home_access() {
  local profile entry
  if [[ -L "$(root_drive)" ]]; then
    printf 'on\n'
    return 0
  fi
  while IFS= read -r profile; do
    for entry in "${PROFILE_FOLDERS[@]}"; do
      if links_outside_prefix "$profile/${entry%%:*}"; then
        printf 'on\n'
        return 0
      fi
    done
  done < <(profile_directories)
  printf 'off\n'
}

# A string value from the prefix's HKCU hive, read straight from user.reg so
# status never has to start Wine. KEY is written as in regedit, with single
# backslashes; user.reg doubles them in its section headers.
user_reg_value() {
  REG_HEADER="[${1//\\/\\\\}]" REG_NAME="\"$2\"=" awk '
    # registry keys ignore case, as set_reg_value matches them
    /^\[/ { inside = index(tolower($0), tolower(ENVIRON["REG_HEADER"])) == 1; next }
    inside && index($0, ENVIRON["REG_NAME"]) == 1 {
      value = substr($0, length(ENVIRON["REG_NAME"]) + 1)
      gsub(/^"|"$/, "", value)
      print value
      exit
    }' "$(environment_prefix)/user.reg" 2>/dev/null
}

set_user_reg_value() {
  set_reg_value user.reg "$@"
}

# FILE is user.reg (HKCU) or system.reg (HKLM); only while nothing runs.
set_reg_value() {
  local reg
  reg="$(environment_prefix)/$1"
  [[ -f "$reg" ]] || die 'the Wine prefix is not initialized yet'
  /usr/bin/perl -MCwd -MIO::Handle -e '
    my ($path, $key, $name, $value) = @ARGV;
    open(my $in, "<:raw", $path) or die "$path: $!";
    my $text = do { local $/; <$in> };
    close $in;
    (my $escaped = $key) =~ s/\\/\\\\/g;
    my $header = "[$escaped]";
    my $entry = "\"$name\"=\"$value\"";
    # registry keys are case-insensitive
    my $start = -1;
    while ($text =~ /^(\[.*)$/mg) {
      if (index(lc($1), lc($header)) == 0) { $start = $-[0]; last }
    }
    if ($start < 0) {
      $text =~ s/\n+\z//;
      $text .= "\n\n$header " . time . "\n$entry\n";
    } else {
      # The section may be the last one in the file, with no blank line after it.
      my $end = index($text, "\n\n", $start);
      $end = length($text) if $end < 0;
      my $section = substr($text, $start, $end - $start);
      my $pattern = qr/^"\Q$name\E"=.*$/m;
      if ($section =~ $pattern) {
        $section =~ s/$pattern/$entry/g;
      } else {
        $section =~ s/\n+\z//;
        $section .= "\n$entry";
      }
      substr($text, $start, $end - $start) = $section;
    }
    # Written beside it, on disk, and renamed over it, keeping its mode, so a
    # crash or a full disk leaves the old hive whole rather than a truncated
    # one. A linked hive is written where the link leads, and stays linked.
    $path = Cwd::realpath($path) if -l $path;
    (my $directory = $path) =~ s{/[^/]*\z}{};
    (my $base = $path) =~ s{.*/}{};
    # what a write killed before its rename left
    for my $stale (glob("\Q$directory/.$base.gamebeyond-new.\E*")) {
      my ($owner) = $stale =~ /\.(\d+)\z/;
      unlink $stale if defined $owner && !kill(0, $owner);
    }
    my $temporary = "$directory/.$base.gamebeyond-new.$$";
    $SIG{XFSZ} = "IGNORE";
    my $out;
    my $written = open($out, ">:raw", $temporary)
      && chmod((stat $path)[2] & 07777, $temporary)
      && (print $out $text)
      && $out->flush
      && $out->sync
      && close($out)
      && rename($temporary, $path);
    unless ($written) { my $error = $!; unlink $temporary; die "$path: $error\n" }
  ' "$reg" "$2" "$3" "$4"
}

# Which Windows a prefix reports. Some installers refuse to run below a version
# they expect, and some older games misbehave on a newer one, so this is worth
# choosing rather than hardcoding. An absent value means the Wine default.
WINDOWS_VERSIONS='win10 win81 win7 winxp'

windows_version() {
  local value
  value=$(user_reg_value 'Software\Wine' Version)
  printf '%s\n' "${value:-win10}"
}

set_windows_version() {
  local wanted="$1"
  require_wrapper
  require_stopped
  [[ " $WINDOWS_VERSIONS " == *" $wanted "* ]] ||
    die "windows must be one of: $WINDOWS_VERSIONS"
  set_user_reg_value 'Software\Wine' Version "$wanted"
  printf 'Windows version set to %s; restart the environment to apply it.\n' "$wanted"
}

# Retina draws Windows programs at the display's full pixel density instead of
# scaling them up from half of it: sharper, at up to four times the pixels to
# render. The Mac driver reads it once per prefix, not per program.
retina() {
  [[ "$(user_reg_value 'Software\Wine\Mac Driver' RetinaMode)" == [yY]* ]] &&
    echo on || echo off
}

set_retina() {
  require_wrapper
  require_stopped
  case "$1" in
    on) set_user_reg_value 'Software\Wine\Mac Driver' RetinaMode y ;;
    off) set_user_reg_value 'Software\Wine\Mac Driver' RetinaMode n ;;
    *) die 'retina must be on or off' ;;
  esac
  printf 'Retina %s; restart the environment to apply it.\n' "$1"
}
