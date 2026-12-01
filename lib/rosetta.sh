# Rosetta 2, Apple's translator for Intel code, which the engine runs through.

rosetta_installed() {
  /usr/bin/pgrep -q oahd ||
    pkgutil --pkg-info com.apple.pkg.RosettaUpdateAuto >/dev/null 2>&1
}

# Apple's own installer; it needs no password.
install_rosetta() {
  if rosetta_installed; then
    printf 'Rosetta is already installed.\n'
    return 0
  fi
  printf 'Installing Rosetta from Apple...\n'
  /usr/sbin/softwareupdate --install-rosetta --agree-to-license ||
    die 'Rosetta could not be installed; try again, or run: softwareupdate --install-rosetta'
}
