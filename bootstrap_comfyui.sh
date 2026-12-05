#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# ComfyUI + ComfyUI-Manager + aria2 Bootstrap Script (Ubuntu 24.04)
# Designed for nova-cloud.ai and similar GPU cloud providers.
# ==============================================================================

PORT="${PORT:-8188}"
TORCH_INDEX_URL="${TORCH_INDEX_URL:-https://download.pytorch.org/whl/cu130}"
ENABLE_CLOUDFLARE_TUNNEL="${ENABLE_CLOUDFLARE_TUNNEL:-1}" # Set to 0 to disable Cloudflare Quick Tunnel
ENABLE_SYSTEMD="${ENABLE_SYSTEMD:-1}"                     # Set to 1 to auto-start on boot (when systemd is available)
HIGH_VRAM="${HIGH_VRAM:-0}"                               # Set to 1 (or pass --highvram) for --disable-dynamic-vram --highvram (e.g. RTX PRO 6000 96GB)
COMFY_ARGS="${COMFY_ARGS:-}"                              # Optional extra flags passed to ComfyUI main.py
INIT_PACKS="${INIT_PACKS:-}"                              # Comma-separated model packs from models.yaml
MODELS_CONFIG="${MODELS_CONFIG:-}"                        # Optional path or URL to models.yaml
CALLER_DIR="$(pwd)"

# Parse optional CLI arguments (e.g. -init MOSS_image or --highvram)
while [[ $# -gt 0 ]]; do
  case "$1" in
    -init|--init)
      [[ $# -lt 2 ]] && { echo "Error: $1 requires a pack name (e.g. -init MOSS_image)." >&2; exit 1; }
      if [ -n "$INIT_PACKS" ]; then
        INIT_PACKS="${INIT_PACKS},$2"
      else
        INIT_PACKS="$2"
      fi
      shift 2
      ;;
    --models-file|-m)
      [[ $# -lt 2 ]] && { echo "Error: $1 requires a path or URL to models.yaml." >&2; exit 1; }
      MODELS_CONFIG="$2"
      shift 2
      ;;
    -highvram|--highvram)
      HIGH_VRAM=1
      shift
      ;;
    -h|--help)
      cat <<'USAGE'
Usage: bootstrap_comfyui.sh [-init <pack1[,pack2]>] [--models-file <path|url>] [--highvram]

Options:
  -init, --init <packs>       Model pack(s) from models.yaml to download after install
  -m, --models-file <path>    Path or URL to models.yaml (defaults to ./models.yaml or $COMFY_DIR/models.yaml)
  --highvram                  Pass --disable-dynamic-vram --highvram to ComfyUI (recommended for 96GB+ GPUs like RTX PRO 6000)
  -h, --help                  Show this help message
USAGE
      exit 0
      ;;
    *)
      echo "Error: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

COMFY_LAUNCH_ARGS="--listen 0.0.0.0 --port ${PORT}"
if [ "$HIGH_VRAM" = "1" ]; then
  COMFY_LAUNCH_ARGS="${COMFY_LAUNCH_ARGS} --disable-dynamic-vram --highvram"
fi
if [ -n "$COMFY_ARGS" ]; then
  COMFY_LAUNCH_ARGS="${COMFY_LAUNCH_ARGS} ${COMFY_ARGS}"
fi

# Use /workspace if available and writable, otherwise $HOME (e.g., /home/ubuntu)
if [ -d "/workspace" ] && [ -w "/workspace" ]; then
  BASE_DIR="${BASE_DIR:-/workspace}"
else
  BASE_DIR="${BASE_DIR:-$HOME}"
fi
export COMFY_DIR="$BASE_DIR/ComfyUI"

# Handle root vs non-root user
SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then
  SUDO="sudo"
fi
RUN_USER="$(whoami)"

echo "==> [1/7] Installing system packages (git, aria2, ffmpeg, build-essential)..."
export DEBIAN_FRONTEND=noninteractive
$SUDO apt-get update -y
$SUDO apt-get install -y --no-install-recommends \
  ca-certificates \
  curl \
  wget \
  git \
  aria2 \
  ffmpeg \
  libgl1 \
  libglib2.0-0 \
  build-essential

echo "==> [2/7] Installing uv (fast Python & venv manager)..."
if ! command -v uv >/dev/null 2>&1; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
fi
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"

echo "==> [3/7] Cloning ComfyUI into $COMFY_DIR (shallow clone)..."
if [ ! -d "$COMFY_DIR/.git" ]; then
  git clone --depth 1 --single-branch https://github.com/comfyanonymous/ComfyUI.git "$COMFY_DIR"
else
  echo "    ComfyUI already exists, pulling latest..."
  git -C "$COMFY_DIR" pull --ff-only || true
fi

echo "==> [4/7] Creating venv and installing PyTorch + ComfyUI dependencies..."
if [ ! -d "$COMFY_DIR/.venv" ]; then
  # --seed installs pip inside the venv so ComfyUI-Manager can install node deps.
  # --python-preference only-managed uses uv's standalone Python 3.12, which bundles
  # Python.h (needed by Triton JIT) and avoids Ubuntu's python3.12-dev apt conflicts.
  uv venv --seed --python 3.12 --python-preference only-managed "$COMFY_DIR/.venv"
fi

# shellcheck disable=SC1091
source "$COMFY_DIR/.venv/bin/activate"

uv pip install --python "$COMFY_DIR/.venv/bin/python" --upgrade \
  torch torchvision torchaudio --index-url "$TORCH_INDEX_URL"
uv pip install --python "$COMFY_DIR/.venv/bin/python" \
  --extra-index-url "$TORCH_INDEX_URL" \
  -r "$COMFY_DIR/requirements.txt"

# Verify PyTorch CUDA version (and enforce $TORCH_INDEX_URL if requirements.txt swapped it)
TORCH_CUDA=$("$COMFY_DIR/.venv/bin/python" -c "import torch; print(torch.version.cuda or '')")
if [[ "$TORCH_INDEX_URL" == *"/cu13"* && "$TORCH_CUDA" != 13.* ]]; then
  echo "    Detected PyTorch CUDA ${TORCH_CUDA:-none}; enforcing $TORCH_INDEX_URL..."
  uv pip install --python "$COMFY_DIR/.venv/bin/python" --upgrade \
    --reinstall-package torch --reinstall-package torchvision --reinstall-package torchaudio \
    --index-url "$TORCH_INDEX_URL" \
    torch torchvision torchaudio
fi
"$COMFY_DIR/.venv/bin/python" -c "import torch; print(f'    PyTorch {torch.__version__} (CUDA {torch.version.cuda})')"

echo "==> [5/7] Installing custom nodes (ComfyUI-Manager, comfyui-civit-auto-dl)..."
MANAGER_DIR="$COMFY_DIR/custom_nodes/ComfyUI-Manager"
mkdir -p "$COMFY_DIR/custom_nodes"
if [ ! -d "$MANAGER_DIR/.git" ]; then
  git clone --depth 1 --single-branch https://github.com/Comfy-Org/ComfyUI-Manager.git "$MANAGER_DIR"
else
  git -C "$MANAGER_DIR" pull --ff-only || true
fi

if [ -f "$MANAGER_DIR/requirements.txt" ]; then
  uv pip install --python "$COMFY_DIR/.venv/bin/python" -r "$MANAGER_DIR/requirements.txt"
fi

CIVIT_AUTO_DL_DIR="$COMFY_DIR/custom_nodes/comfyui-civit-auto-dl"
if [ ! -d "$CIVIT_AUTO_DL_DIR/.git" ]; then
  git clone --depth 1 --single-branch https://github.com/seanmurph/comfyui-civit-auto-dl.git "$CIVIT_AUTO_DL_DIR"
else
  git -C "$CIVIT_AUTO_DL_DIR" pull --ff-only || true
fi

# Setup config 
"$COMFY_DIR/.venv/bin/python" - <<'EOF'
import configparser
import os

cfg_path = os.path.join(os.environ["COMFY_DIR"], "user", "__manager", "config.ini")
os.makedirs(os.path.dirname(cfg_path), exist_ok=True)

cp = configparser.ConfigParser()
if os.path.exists(cfg_path):
    cp.read(cfg_path)

if "default" not in cp:
    cp["default"] = {}

cp["default"]["network_mode"] = "personal_cloud"
cp["default"]["allow_flagged_nodepack_install"] = "true"

with open(cfg_path, "w") as f:
    cp.write(f)
EOF

echo "==> [6/7] Installing comfy-url & civitdl helpers + cloudflared..."
$SUDO tee /usr/local/bin/comfy-url >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

for log in "/workspace/ComfyUI/tunnel.log" "$HOME/ComfyUI/tunnel.log" "/home/ubuntu/ComfyUI/tunnel.log"; do
  if [ -f "$log" ]; then
    url=$(grep -oE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$log" | tail -n1 || true)
    if [ -n "$url" ]; then
      echo "$url"
      exit 0
    fi
  fi
done

echo "No Cloudflare tunnel URL found in tunnel.log yet." >&2
exit 1
EOF
$SUDO chmod +x /usr/local/bin/comfy-url

$SUDO tee /usr/local/bin/civitdl >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: civitdl [-d <dir>] <url> [output_filename]

Environment variables:
  CF_API_KEY       CivitAI API key (falls back to CIVITAI_API_KEY if unset)

Options:
  -d, --dir <dir>  Directory to save the downloaded file into
  -h, --help       Show this help message
USAGE
}

DEST_DIR=""
POSITIONAL=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--dir)
      [[ $# -lt 2 ]] && { echo "Error: $1 requires a directory argument." >&2; exit 1; }
      DEST_DIR="$2"
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    --) shift; POSITIONAL+=("$@"); break ;;
    -*) echo "Error: Unknown option: $1" >&2; usage >&2; exit 1 ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done

[[ ${#POSITIONAL[@]} -lt 1 ]] && { usage >&2; exit 1; }

URL="${POSITIONAL[0]}"
OUT="${POSITIONAL[1]:-}"
TOKEN="${CF_API_KEY:-${CIVITAI_API_KEY:-}}"
USER_AGENT="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

if [[ -n "$TOKEN" ]]; then
  [[ "$URL" == *"?"* ]] && AUTH_URL="${URL}&token=${TOKEN}" || AUTH_URL="${URL}?token=${TOKEN}"
else
  echo "Warning: CF_API_KEY is not set; proceeding without auth token..." >&2
  AUTH_URL="$URL"
fi

echo "Resolving link with curl..."
FINAL_URL=$(curl -s -L -I -w '%{url_effective}' -o /dev/null --user-agent "$USER_AGENT" "$AUTH_URL" || true)
if [[ -z "$FINAL_URL" || "$FINAL_URL" == "$AUTH_URL" ]]; then
  FINAL_URL=$(curl -s -L -r 0-1 -w '%{url_effective}' -o /dev/null --user-agent "$USER_AGENT" "$AUTH_URL" || true)
fi
[[ -z "$FINAL_URL" ]] && { echo "Error: Failed to resolve download URL." >&2; exit 1; }

echo "Link resolved. Handing off to aria2c..."
ARIA_OPTS=(
  -c -x16 -s16 -k1M -j1
  --file-allocation=none
  --summary-interval=0
  --content-disposition=true
  --user-agent="$USER_AGENT"
  --header="Accept: */*"
  --header="Referer: https://civitai.com/"
)
[[ -n "$DEST_DIR" ]] && { mkdir -p "$DEST_DIR"; ARIA_OPTS+=(-d "$DEST_DIR"); }
[[ -n "$OUT" ]] && ARIA_OPTS+=(-o "$OUT")

aria2c "${ARIA_OPTS[@]}" "$FINAL_URL"
EOF
$SUDO chmod +x /usr/local/bin/civitdl

$SUDO tee /usr/local/bin/comfy-models >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [ -d "/workspace/ComfyUI" ]; then
  COMFY_DIR="${COMFY_DIR:-/workspace/ComfyUI}"
else
  COMFY_DIR="${COMFY_DIR:-$HOME/ComfyUI}"
fi

PYTHON_BIN="$COMFY_DIR/.venv/bin/python"
if [ ! -x "$PYTHON_BIN" ]; then
  PYTHON_BIN="$(command -v python3)"
fi

exec "$PYTHON_BIN" - "$@" <<'PYEOF'
import argparse
import os
import shutil
import subprocess
import sys
import urllib.request

try:
    import yaml
except ImportError:
    print("Error: PyYAML is required (run inside ComfyUI's venv or install pyyaml).", file=sys.stderr)
    sys.exit(1)

def resolve_comfy_dir() -> str:
    env_dir = os.environ.get("COMFY_DIR")
    if env_dir:
        return os.path.expanduser(env_dir)
    if os.path.isdir("/workspace/ComfyUI"):
        return "/workspace/ComfyUI"
    return os.path.expanduser("~/ComfyUI")

def load_config(config_arg: str | None, comfy_dir: str) -> tuple[dict, str]:
    candidates = []
    if config_arg:
        candidates.append(config_arg)
    if os.environ.get("MODELS_CONFIG"):
        candidates.append(os.environ["MODELS_CONFIG"])
    candidates.extend([
        os.path.join(os.getcwd(), "models.yaml"),
        os.path.join(comfy_dir, "models.yaml"),
    ])

    source = None
    for c in candidates:
        if c.startswith(("http://", "https://")) or os.path.isfile(c):
            source = c
            break

    if not source:
        print("Error: Could not find models.yaml.", file=sys.stderr)
        print("Looked in: " + ", ".join(candidates), file=sys.stderr)
        sys.exit(1)

    if source.startswith(("http://", "https://")):
        headers = {}
        gh_token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
        if gh_token and "githubusercontent.com" in source:
            headers["Authorization"] = f"Bearer {gh_token}"
        req = urllib.request.Request(source, headers=headers)
        with urllib.request.urlopen(req, timeout=20) as resp:
            raw = resp.read().decode("utf-8")
        data = yaml.safe_load(raw) or {}
    else:
        with open(source, "r", encoding="utf-8") as f:
            data = yaml.safe_load(f) or {}

    if not isinstance(data, dict):
        print(f"Error: Expected a top-level YAML mapping of packs in {source}.", file=sys.stderr)
        sys.exit(1)

    return data, source

def normalize_hf_url(url: str) -> str:
    if "huggingface.co/" in url and "/blob/" in url:
        return url.replace("/blob/", "/resolve/", 1)
    return url

def download_item(item: dict, comfy_dir: str, dry_run: bool = False) -> None:
    url = item.get("url")
    dest = item.get("dest")
    filename = item.get("filename") or item.get("out") or ""

    if not url or not dest:
        raise ValueError(f"Each entry must have 'url' and 'dest': {item}")

    dest_dir = dest if os.path.isabs(dest) else os.path.join(comfy_dir, "models", dest)

    if filename:
        target_path = os.path.join(dest_dir, filename)
        aria_ctrl = target_path + ".aria2"
        if os.path.isfile(target_path) and not os.path.exists(aria_ctrl):
            print(f"  [skip] Already exists: {target_path}")
            return

    is_civitai = "civitai.com" in url
    is_hf = "huggingface.co" in url
    if is_hf:
        url = normalize_hf_url(url)

    label = filename or url.split("?")[0].rstrip("/").split("/")[-1]
    source_tag = "civitai" if is_civitai else ("huggingface" if is_hf else "direct")
    print(f"  [pull:{source_tag}] {label} -> {dest_dir}")

    if dry_run:
        return

    os.makedirs(dest_dir, exist_ok=True)

    if is_civitai:
        civitdl_bin = shutil.which("civitdl")
        if not civitdl_bin:
            raise RuntimeError("'civitdl' not found on PATH.")
        cmd = [civitdl_bin, "-d", dest_dir, url]
        if filename:
            cmd.append(filename)
    else:
        aria2c_bin = shutil.which("aria2c")
        if not aria2c_bin:
            raise RuntimeError("'aria2c' not found on PATH.")
        cmd = [
            aria2c_bin,
            "-c", "-x16", "-s16", "-k1M", "-j1",
            "--file-allocation=none",
            "--summary-interval=0",
            "--content-disposition=true",
            "-d", dest_dir,
        ]
        if filename:
            cmd.extend(["-o", filename])
        hf_token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
        if is_hf and hf_token:
            cmd.append(f"--header=Authorization: Bearer {hf_token}")
        cmd.append(url)

    subprocess.run(cmd, check=True)

def main() -> None:
    parser = argparse.ArgumentParser(prog="comfy-models")
    parser.add_argument("-c", "--config", help="Path or URL to models.yaml")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="List available model packs")
    pull_p = sub.add_parser("pull", help="Download one or more model packs")
    pull_p.add_argument("packs", nargs="+", help="Pack name(s)")
    pull_p.add_argument("--dry-run", action="store_true")

    args = parser.parse_args()
    comfy_dir = resolve_comfy_dir()
    data, source = load_config(args.config, comfy_dir)

    if args.command == "list":
        print(f"Config: {source}")
        for name, items in data.items():
            count = len(items) if isinstance(items, list) else 0
            print(f"  - {name} ({count} file{'s' if count != 1 else ''})")
        return

    requested: list[str] = []
    for raw in args.packs:
        for part in raw.split(","):
            part = part.strip()
            if part:
                requested.append(part)

    missing = [p for p in requested if p not in data]
    if missing:
        print(f"Error: Unknown pack(s): {', '.join(missing)}", file=sys.stderr)
        print(f"Available packs in {source}: {', '.join(data.keys())}", file=sys.stderr)
        sys.exit(1)

    for pack in requested:
        items = data.get(pack) or []
        print(f"==> Pulling pack '{pack}' ({len(items)} item(s)) from {source}...")
        for item in items:
            download_item(item, comfy_dir, dry_run=args.dry_run)

    print("==> All requested model packs finished.")

if __name__ == "__main__":
    main()
PYEOF
EOF
$SUDO chmod +x /usr/local/bin/comfy-models

# Persist models.yaml into $COMFY_DIR/models.yaml if present alongside the script
if [ -n "$MODELS_CONFIG" ] && [ -f "$MODELS_CONFIG" ]; then
  cp "$MODELS_CONFIG" "$COMFY_DIR/models.yaml"
elif [ -f "$CALLER_DIR/models.yaml" ]; then
  cp "$CALLER_DIR/models.yaml" "$COMFY_DIR/models.yaml"
fi

if [ "$ENABLE_CLOUDFLARE_TUNNEL" = "1" ] && ! command -v cloudflared >/dev/null 2>&1; then
  echo "    Installing cloudflared..."
  curl -fsSL https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 \
    -o /tmp/cloudflared
  chmod +x /tmp/cloudflared
  $SUDO mv /tmp/cloudflared /usr/local/bin/cloudflared
fi

echo "==> [7/7] Configuring firewall & starting ComfyUI on 0.0.0.0:${PORT}..."
if command -v ufw >/dev/null 2>&1; then
  if $SUDO ufw status 2>/dev/null | grep -q "Status: active"; then
    $SUDO ufw allow "${PORT}/tcp"
    echo "    Opened port ${PORT}/tcp in UFW."
  fi
fi

# Stop any previously running manual processes
pkill -f "main.py.*--port ${PORT}" || true
pkill -f "cloudflared tunnel" || true

USE_SYSTEMD=0
if [ "$ENABLE_SYSTEMD" = "1" ] && [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
  USE_SYSTEMD=1
fi

if [ "$USE_SYSTEMD" = "1" ]; then
  echo "    Setting up systemd services for auto-start on boot..."
  $SUDO tee /etc/systemd/system/comfyui.service >/dev/null <<EOF
[Unit]
Description=ComfyUI Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${RUN_USER}
WorkingDirectory=${COMFY_DIR}
ExecStart=${COMFY_DIR}/.venv/bin/python main.py ${COMFY_LAUNCH_ARGS}
Restart=always
RestartSec=5
StandardOutput=append:${COMFY_DIR}/comfyui.log
StandardError=append:${COMFY_DIR}/comfyui.log

[Install]
WantedBy=multi-user.target
EOF

  $SUDO systemctl daemon-reload
  $SUDO systemctl enable comfyui
  $SUDO systemctl restart comfyui

  if [ "$ENABLE_CLOUDFLARE_TUNNEL" = "1" ]; then
    $SUDO tee /etc/systemd/system/comfyui-tunnel.service >/dev/null <<EOF
[Unit]
Description=Cloudflare Quick Tunnel for ComfyUI
After=comfyui.service network-online.target
Requires=comfyui.service

[Service]
Type=simple
User=${RUN_USER}
ExecStart=/usr/local/bin/cloudflared tunnel --url http://127.0.0.1:${PORT}
Restart=always
RestartSec=5
StandardOutput=append:${COMFY_DIR}/tunnel.log
StandardError=append:${COMFY_DIR}/tunnel.log

[Install]
WantedBy=multi-user.target
EOF
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable --now comfyui-tunnel
    sleep 5
    TUNNEL_URL=$(comfy-url 2>/dev/null || true)
  fi
else
  echo "    Starting via nohup (systemd not active or disabled)..."
  cd "$COMFY_DIR"
  # shellcheck disable=SC2086
  nohup "$COMFY_DIR/.venv/bin/python" main.py $COMFY_LAUNCH_ARGS \
    > "$COMFY_DIR/comfyui.log" 2>&1 &

  if [ "$ENABLE_CLOUDFLARE_TUNNEL" = "1" ]; then
    nohup cloudflared tunnel --url "http://127.0.0.1:${PORT}" \
      > "$COMFY_DIR/tunnel.log" 2>&1 &
    sleep 5
    TUNNEL_URL=$(comfy-url 2>/dev/null || true)
  fi
fi

sleep 2
PUBLIC_IP=$(curl -fsS --max-time 3 https://api.ipify.org 2>/dev/null || echo "<YOUR_INSTANCE_IP>")

echo ""
echo "=================================================================="
echo " ComfyUI + ComfyUI-Manager is running!"
echo " Config: $COMFY_DIR/user/__manager/config.ini (network_mode=personal_cloud)"
echo " Args:   $COMFY_LAUNCH_ARGS"
echo " Logs:   $COMFY_DIR/comfyui.log"
if [ "$USE_SYSTEMD" = "1" ]; then
  echo " Mode:   systemd (auto-starts on reboot)"
fi
echo "=================================================================="
echo " Access options:"
echo "  1. Direct (if port $PORT is open in your cloud provider dashboard):"
echo "     http://${PUBLIC_IP}:${PORT}"
echo ""
echo "  2. SSH Tunnel (most secure - run on your local machine):"
echo "     ssh -N -L ${PORT}:127.0.0.1:${PORT} ${RUN_USER}@${PUBLIC_IP}"
echo "     Then open: http://localhost:${PORT}"
if [ -n "${TUNNEL_URL:-}" ]; then
  echo ""
  echo "  3. Cloudflare Quick Tunnel:"
  echo "     ${TUNNEL_URL}"
  echo "     (Run 'comfy-url' anytime to retrieve the current tunnel URL)"
fi
echo "=================================================================="

# Pull any requested model packs after ComfyUI is already up and reachable
if [ -n "$INIT_PACKS" ]; then
  echo ""
  echo "==> Downloading initial model pack(s): $INIT_PACKS"
  PULL_ARGS=()
  if [ -n "$MODELS_CONFIG" ]; then
    PULL_ARGS+=(--config "$MODELS_CONFIG")
  elif [ -f "$COMFY_DIR/models.yaml" ]; then
    PULL_ARGS+=(--config "$COMFY_DIR/models.yaml")
  fi
  comfy-models "${PULL_ARGS[@]}" pull "$INIT_PACKS"
fi
