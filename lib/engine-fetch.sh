# engine-fetch: the pinned GameBeyondEngine release (lib/engine-release.sh),
# downloaded, checked against its checksum and staged as engine-stage stages a
# local build. Everything it writes is under Engines/. The partial download is
# kept there so an interrupted fetch resumes; the unpacked tree is removed
# however the command ends, and only stage_gamebeyond_engine's swap ever puts
# an engine where one is looked for.

ENGINE_DOWNLOADS="$GAMEBEYOND_ENGINES/.downloads"
# Global, not local: the exit cleanup that removes it runs after the function.
ENGINE_UNPACK="$ENGINE_DOWNLOADS/unpacked"

# For the app's "about N MB"; empty while the release is not pinned.
engine_release_megabytes() {
  [[ -n "$ENGINE_RELEASE_BYTES" ]] || return 0
  printf '%s\n' $(( (ENGINE_RELEASE_BYTES + 500000) / 1000000 ))
}

remove_engine_unpack() {
  /bin/rm -rf "$ENGINE_UNPACK"
}

# Resumes ARCHIVE. A partial that cannot be resumed (the server refuses its
# range: HTTP 416, curl 33 or 36) would fail the same way on every later
# fetch, so it goes and the download starts over once.
download_engine_archive() {
  local archive="$1" attempt status code
  for attempt in 1 2; do
    status=0
    # file:// only for the tests' override; a redirect may only go to https.
    code=$(curl --fail --location --progress-bar --proto '=https,file' --proto-redir '=https' \
      --tlsv1.2 --retry 3 --continue-at - --write-out '%{http_code}' \
      --output "$archive" "$ENGINE_RELEASE_URL") || status=$?
    (( status != 0 )) || return 0
    [[ "$status" == 33 || "$status" == 36 || "$code" == 416 ]] || break
    /bin/rm -f "$archive"
  done
  die "could not download GameBeyondEngine from $ENGINE_RELEASE_URL"
}

fetch_gamebeyond_engine() {
  [[ -n "$ENGINE_RELEASE_SHA256" ]] ||
    die "this GameBeyond has no checksum for GameBeyondEngine $ENGINE_RELEASE_VERSION; set ENGINE_RELEASE_SHA256 in lib/engine-release.sh"
  lock_engines
  remove_other_engine_downloads
  # Already here: staging it again only relinks it.
  if validate_gamebeyond_engine "$GAMEBEYOND_ENGINES/$ENGINE_RELEASE_NAME"; then
    stage_gamebeyond_engine "$GAMEBEYOND_ENGINES/$ENGINE_RELEASE_NAME"
  else
    download_gamebeyond_engine
  fi
  remove_unused_engines
}

download_gamebeyond_engine() {
  local archive actual size signal_traps
  mkdir -p "$ENGINE_DOWNLOADS"
  archive="$ENGINE_DOWNLOADS/$ENGINE_RELEASE_ASSET.part"
  remove_engine_unpack
  on_exit remove_engine_unpack
  # Cancel in the app is a SIGTERM; a plain exit status for it, for the
  # fetch only: the caller's own traps come back after.
  signal_traps=$(trap -p INT TERM HUP)
  trap 'exit 130' INT TERM HUP

  if [[ ! -f "$archive" ]] ||
     [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" != "$ENGINE_RELEASE_SHA256" ]]; then
    size=$(engine_release_megabytes)
    printf 'Downloading the Windows engine%s...\n' "${size:+ (about $size MB)}"
    download_engine_archive "$archive"
  fi
  printf 'Checking the download...\n'
  actual=$(shasum -a 256 "$archive" | awk '{print $1}')
  if [[ "$actual" != "$ENGINE_RELEASE_SHA256" ]]; then
    # Not kept: resuming onto a bad file would fail the same way for good.
    /bin/rm -f "$archive"
    die 'the downloaded GameBeyondEngine does not match its checksum; nothing was installed'
  fi

  printf 'Unpacking the Windows engine...\n'
  mkdir -p "$ENGINE_UNPACK"
  tar -xJf "$archive" -C "$ENGINE_UNPACK" || die 'could not unpack GameBeyondEngine'
  [[ -d "$ENGINE_UNPACK/$ENGINE_RELEASE_NAME" ]] ||
    die "the GameBeyondEngine archive has no $ENGINE_RELEASE_NAME folder"
  # --replace: a valid engine under this name was handled above, so whatever
  # is there now is damaged and the verified release should take its place.
  stage_gamebeyond_engine "$ENGINE_UNPACK/$ENGINE_RELEASE_NAME" --replace
  mark_engine_released "$ENGINE_RELEASE_NAME"
  /bin/rm -f "$archive"
  trap - INT TERM HUP
  eval "$signal_traps"
}
