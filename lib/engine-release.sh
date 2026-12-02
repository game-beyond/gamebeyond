# The GameBeyondEngine release this version of GameBeyond is pinned to, as
# GameBeyondEngine's scripts/package.sh produces it: one xz tarball holding a
# single top-level directory named after the artifact.
#
# ENGINE_RELEASE_SHA256 is the first field of the .tar.xz.sha256 that
# package.sh writes; ENGINE_RELEASE_BYTES is `stat -f %z` of the tarball.
# engine-fetch refuses to run while the checksum is empty.
ENGINE_RELEASE_VERSION='1.0.0-beta.1'
ENGINE_RELEASE_SHA256='63a887029ad03de0eddabafec258be7d7694c17d938986fd49fb662621bb4457'
ENGINE_RELEASE_BYTES='228102872'

ENGINE_RELEASE_NAME="gamebeyond-engine-$ENGINE_RELEASE_VERSION"
ENGINE_RELEASE_ASSET="$ENGINE_RELEASE_NAME.tar.xz"
ENGINE_RELEASE_DEFAULT_URL="https://github.com/game-beyond/gamebeyond-engine/releases/download/v$ENGINE_RELEASE_VERSION/$ENGINE_RELEASE_ASSET"
# Overridable so the tests can fetch a tiny fake archive over file://.
ENGINE_RELEASE_URL="${GAMEBEYOND_ENGINE_URL:-$ENGINE_RELEASE_DEFAULT_URL}"
ENGINE_RELEASE_SHA256="${GAMEBEYOND_ENGINE_SHA256:-$ENGINE_RELEASE_SHA256}"
