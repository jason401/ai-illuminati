#!/bin/zsh
# Engine check of the picture engine (app/resources/mlx_image) with a tiny random model: needs MLX, so it runs in a
# throwaway venv (never the app's ~/.ai-illuminati venv). Set MLX_IMAGE_CHECK_PYTHON to reuse a python that has
# mlx and tokenizers. Apple Silicon only.
set -eu
cd "${0:A:h}/.."
PY=${MLX_IMAGE_CHECK_PYTHON-}
if [[ -z $PY ]]; then
  BASE=$(command -v /opt/homebrew/bin/python3 || command -v python3)
  VENV=$(mktemp -d /tmp/mlx-image-venv.XXXXXX)
  trap 'rm -rf "$VENV"' EXIT
  "$BASE" -m venv "$VENV"
  "$VENV/bin/pip" install -q --disable-pip-version-check mlx tokenizers
  PY="$VENV/bin/python"
fi
PYTHONDONTWRITEBYTECODE=1 "$PY" tools/mlx_image_check.py
