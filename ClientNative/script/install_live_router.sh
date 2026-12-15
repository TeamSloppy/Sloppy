#!/usr/bin/env bash
# Explicit opt-in. Accept an existing GGUF or download the pinned release.
set -euo pipefail
umask 077
model=Qwen3-1.7B-Q8_0.gguf
revision=90862c4b9d2787eaed51d12237eafdfe7c5f6077
digest=061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a
directory="$HOME/.sloppy/models/live"
target="$directory/$model"

if [[ $# -gt 1 || "${1:-}" == -* ]]; then
    echo "Usage: $0 [path/to/$model]" >&2
    exit 2
fi
if [[ ! -x /opt/homebrew/bin/llama-server && ! -x /usr/local/bin/llama-server ]]; then
    echo 'Install llama.cpp with brew install llama.cpp first.' >&2
    exit 1
fi
verify() {
    [[ "$(/usr/bin/shasum -a 256 "$1" | cut -d ' ' -f 1)" == "$digest" ]]
}
if [[ -e "$target" || -L "$target" ]]; then
    if [[ -f "$target" ]] && verify "$target"; then
        echo "Already installed at $target"
        exit 0
    fi
    echo "Unexpected model at $target. Leaving it unchanged." >&2
    exit 1
fi
mkdir -p "$directory"
partial="$(mktemp "$directory/.live-XXXXXXXX")"
trap 'rm -f "$partial"' EXIT
if [[ $# == 1 ]]; then
    cat "$1" > "$partial"
else
    /usr/bin/curl -q -fL --retry 3 --proto '=https' --proto-redir '=https' \
        "https://huggingface.co/Qwen/Qwen3-1.7B-GGUF/resolve/$revision/$model" -o "$partial"
fi
if ! verify "$partial"; then
    echo 'SHA-256 mismatch. No model was installed.' >&2
    exit 1
fi
ln "$partial" "$target"
echo "Installed $target. Reopen Live to enable local app launches."
