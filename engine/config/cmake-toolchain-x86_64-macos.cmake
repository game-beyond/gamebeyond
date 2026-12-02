# CMake toolchain: x86_64 Mach-O on an arm64 macOS host.
# See config/meson-cross-x86_64-macos.txt for the rationale.
set(CMAKE_SYSTEM_NAME Darwin)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(CMAKE_OSX_ARCHITECTURES x86_64 CACHE STRING "" FORCE)

# never search the arm64 Homebrew prefix for link inputs
set(CMAKE_FIND_FRAMEWORK LAST)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM BOTH)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(CMAKE_IGNORE_PATH "/opt/homebrew;/opt/homebrew/lib;/opt/homebrew/include;/usr/local;/usr/local/lib;/usr/local/include")
