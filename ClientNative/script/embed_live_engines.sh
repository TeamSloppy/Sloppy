#!/bin/bash
# Build the two inference helpers for distribution. Only model data is
# downloaded by Companion. Never copy binaries or dylibs from Homebrew.
set -euo pipefail
app="${1:?expected a Companion app}"
cache="${2:?expected a build directory}"
helpers="$app/Contents/Helpers"
licenses="$app/Contents/Resources/LiveLicenses"
mkdir -p "$cache" "$helpers" "$licenses"
command -v cmake >/dev/null

build_engine() {
    local project="$1" revision="$2" checksum="$3" tool="$4"
    shift 4
    local build="$cache/$revision"
    local src="$build/source" archive="$build/source.tar.gz"
    local arch output
    local parts=()
    mkdir -p "$build"
    if ! [[ -f "$archive" ]] || ! echo "$checksum  $archive" | shasum -a 256 -c - >/dev/null; then
        curl -q --proto '=https' --proto-redir '=https' -fLsS --retry 3 \
            "https://codeload.github.com/ggml-org/$project/tar.gz/$revision" -o "$archive.part"
        echo "$checksum  $archive.part" | shasum -a 256 -c - >&2
        mv "$archive.part" "$archive"
    fi
    if [[ ! -f "$src/.extracted" ]]; then
        mkdir -p "$src"
        tar xzf "$archive" -C "$src" --strip-components=1
        touch "$src/.extracted"
    fi
    src="$(cd "$src" && pwd -P)"
    cp "$src/LICENSE" "$licenses/$project.txt"
    for file in "$src"/licenses/LICENSE-* "$src"/vendor/*/LICENSE; do
        [[ -f "$file" ]] || continue
        cp "$file" "$licenses/$project-$(basename "$(dirname "$file")")-$(basename "$file").txt"
    done
    for arch in arm64 x86_64; do
        mkdir -p "$build/$arch"
        output="$(cd "$build/$arch" && pwd -P)"
        cmake -S "$src" -B "$output" -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
            -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_METAL=ON \
            -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_ACCELERATE=ON -DGGML_CCACHE=OFF "$@" >&2
        cmake --build "$output" --target "$tool" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-4}" >&2
        parts+=("$output/bin/$tool")
    done
    xcrun lipo -create "${parts[@]}" -output "$helpers/$tool"
    xcrun lipo "$helpers/$tool" -verify_arch arm64 x86_64
    local deps
    deps="$(otool -arch all -L "$helpers/$tool")"
    if echo "$deps" | awk '/^[[:space:]]/ && $1 !~ /^\/(System\/Library|usr\/lib)\// {bad=1} END {exit !bad}'; then
        echo "error: unexpected dynamic dependency in $tool" >&2
        echo "$deps" >&2
        exit 1
    fi
}

build_engine whisper.cpp v1.9.1 147267177eef7b22ec3d2476dd514d1b12e160e176230b740e3d1bd600118447 \
    whisper-cli -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_SERVER=OFF
build_engine llama.cpp 8c146a8366304c871efc26057cc90370ccf58dad f45fd05086b1dbeeb431e3e72df5361e75fbcdcfaa8717bbcf3f9461a17ba4ad \
    llama-server -DLLAMA_BUILD_UI=OFF -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_ALL_WARNINGS=OFF -DLLAMA_BUILD_NUMBER=9840 -DLLAMA_BUILD_COMMIT=8c146a83
