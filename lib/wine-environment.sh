# What Wine starts with. Wine hands Windows programs every variable it is
# started with, and the app passes on whatever opened it: a shell's
# NoDefaultCurrentDirectoryInExePath=1 (Claude Code sets it) stopped an
# installer starting its unpacker, and a shell's LANG changes Windows' locale.
# So Wine never gets the caller's environment, only one made here, the same
# however GameBeyond was started.

# What configures Wine and what it loads: only the runtime and the engine's
# bin/engine-env.sh set these, and the caller's are dropped at startup.
WINE_SETTINGS=('WINE*' 'CX_*' 'VK_*' 'MVK_*' 'DXVK_*' 'DXMT_*' 'VKD3D_*' 'D3DM_*'
  'MTL_*' 'GST_*' 'DYLD_*' 'ROSETTA_*' 'ANGLE_*' 'W_*'
  'GAMEBEYOND_DLLPATH_FIRST*' 'GAMEBEYOND_APPEND_SWITCHES')
# Folders only macOS provides, as an app opened from the Finder has on PATH.
WINE_SYSTEM_PATH=/usr/bin:/bin:/usr/sbin:/sbin

wine_setting() {
  local pattern
  for pattern in "${WINE_SETTINGS[@]}"; do
    [[ "$1" != $pattern ]] || return 0
  done
  return 1
}

# GAMEBEYOND_WINE_ENV names the caller's variables Wine gets after all, for a
# developer: 'WINEDEBUG DXVK_*', or '*' for everything as before.
passed_to_wine() {
  local pattern patterns
  read -r -a patterns <<<"${GAMEBEYOND_WINE_ENV:-}"
  for pattern in ${patterns[@]+"${patterns[@]}"}; do
    [[ "$1" != $pattern ]] || return 0
  done
  return 1
}

drop_caller_wine_settings() {
  local name
  for name in $(compgen -e); do
    if wine_setting "$name" && ! passed_to_wine "$name"; then unset "$name"; fi
  done
}

# Runs COMMAND in place of this shell with only: who the user is, fixed
# folders, the Wine settings exported, the variables passed on purpose, and
# any NAME=VALUE given first. PWD keeps a folder reached through a link as
# Wine's current one.
# exec_in_wine_environment [NAME=VALUE...] COMMAND [ARGUMENT...]
exec_in_wine_environment() {
  local name
  local -a variables=("HOME=$HOME" "USER=${USER:-$(id -un)}" "LOGNAME=${LOGNAME:-$(id -un)}"
    "TMPDIR=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)" "PWD=$PWD"
    "PATH=$GAMEBEYOND_ENGINE/bin:$WINE_SYSTEM_PATH")
  for name in $(compgen -e); do
    if wine_setting "$name" || passed_to_wine "$name"; then variables+=("$name=${!name}"); fi
  done
  exec /usr/bin/env -i "${variables[@]}" "$@"
}
