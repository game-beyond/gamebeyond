# engine-fetch: the pinned GameBeyondEngine release (lib/engine-release.sh),
# downloaded, checked against its checksum and staged as engine-stage stages a
# local build. Everything it writes is under Engines/. The partial download is
# kept there so an interrupted fetch resumes; the unpacked tree is removed
# however the command ends, and only stage_gamebeyond_engine's swap ever puts
# an engine where one is looked for.

ENGINE_DOWNLOADS="$GAMEBEYOND_ENGINES/.downloads"
# Global, not local: the EXIT trap that removes it runs after the function.
ENGINE_UNPACK="$ENGINE_DOWNLOADS/unpacked"

# For the app's "about N MB"; empty while the release is not pinned.
engine_release_megabytes() {
  [[ -n "$ENGINE_RELEASE_BYTES" ]] || return 0
  printf '%s\n' $(( (ENGINE_RELEASE_BYTES + 500000) / 1000000 ))
}

fetch_gamebeyond_engine() {
  local archive actual size
  [[ -n "$ENGINE_RELEASE_SHA256" ]] ||
    die "this GameBeyond has no checksum for GameBeyondEngine $ENGINE_RELEASE_VERSION; set ENGINE_RELEASE_SHA256 in lib/engine-release.sh"
  # Already here: staging it again only relinks it.
  if validate_gamebeyond_engine "$GAMEBEYOND_ENGINES/$ENGINE_RELEASE_NAME"; then
    stage_gamebeyond_engine "$GAMEBEYOND_ENGINES/$ENGINE_RELEASE_NAME"
    return 0
  fi

  mkdir -p "$ENGINE_DOWNLOADS"
  archive="$ENGINE_DOWNLOADS/$ENGINE_RELEASE_ASSET.part"
  /bin/rm -rf "$ENGINE_UNPACK"
  # bash skips the EXIT trap when an untrapped signal kills it, and Cancel in
  # the app is a SIGTERM.
  trap '/bin/rm -rf "$ENGINE_UNPACK"' EXIT
  trap 'exit 130' INT TERM HUP

  if [[ ! -f "$archive" ]] ||
     [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" != "$ENGINE_RELEASE_SHA256" ]]; then
    size=$(engine_release_megabytes)
    printf 'Downloading the Windows engine%s...\n' "${size:+ (about $size MB)}"
    # file:// only for the tests' override; a redirect may only go to https.
    curl --fail --location --progress-bar --proto '=https,file' --proto-redir '=https' \
      --tlsv1.2 --retry 3 --continue-at - --output "$archive" "$ENGINE_RELEASE_URL" ||
      die "could not download GameBeyondEngine from $ENGINE_RELEASE_URL"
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
  /bin/rm -f "$archive"
}
