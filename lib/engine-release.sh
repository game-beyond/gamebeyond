# The GameBeyondEngine release this version of GameBeyond is pinned to, as
# engine/scripts/package.sh produces it: one xz tarball holding a
# single top-level directory named after the artifact.
#
# ENGINE_RELEASE_SHA256 is the first field of the .tar.xz.sha256 that
# package.sh writes; ENGINE_RELEASE_BYTES is `stat -f %z` of the tarball.
# engine-fetch refuses to run while the checksum is empty.
ENGINE_RELEASE_VERSION='1.0.0-beta.2'
ENGINE_RELEASE_SHA256='c89afad23ed81bda3e337536ecc3796fc56fc0a00f0e8335c321047d01eba4fa'
ENGINE_RELEASE_BYTES='228085484'

ENGINE_RELEASE_NAME="gamebeyond-engine-$ENGINE_RELEASE_VERSION"
ENGINE_RELEASE_ASSET="$ENGINE_RELEASE_NAME.tar.xz"
ENGINE_RELEASE_DEFAULT_URL="https://github.com/game-beyond/gamebeyond/releases/download/engine-v$ENGINE_RELEASE_VERSION/$ENGINE_RELEASE_ASSET"
# Overridable so the tests can fetch a tiny fake archive over file://.
ENGINE_RELEASE_URL="${GAMEBEYOND_ENGINE_URL:-$ENGINE_RELEASE_DEFAULT_URL}"
ENGINE_RELEASE_SHA256="${GAMEBEYOND_ENGINE_SHA256:-$ENGINE_RELEASE_SHA256}"
