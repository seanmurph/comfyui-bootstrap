# ComfyUI Cloud Bootstrap (Ubuntu 24.04)

Self-contained bootstrap scripts for provisioning **ComfyUI + ComfyUI-Manager + `aria2`** on **nova-cloud.ai** and similar GPU cloud providers running Ubuntu 24.04.

## What It Installs & Configures

- **System tools:** `aria2`, `git`, `curl`, `wget`, `ffmpeg`, `libgl1`, `libglib2.0-0`
- **Python environment:** Installs [`uv`](https://docs.astral.sh/uv/) and creates a seeded Python 3.12 virtual environment (`--seed` includes `pip` for ComfyUI-Manager, while avoiding Ubuntu 24.04's `python3.12-venv` apt version mismatch)
- **ComfyUI + custom nodes:** Shallow-cloned (`--depth 1 --single-branch`) for fast downloads on slow links:
  - [ComfyUI](https://github.com/comfyanonymous/ComfyUI)
  - [ComfyUI-Manager](https://github.com/Comfy-Org/ComfyUI-Manager)
  - [comfyui-civit-auto-dl](https://github.com/seanmurph/comfyui-civit-auto-dl)
- **ComfyUI-Manager config:** Automatically sets `network_mode = personal_cloud` in `ComfyUI/user/__manager/config.ini`
- **Access & Auto-start:**
  - Opens port `8188/tcp` in `ufw` (if active)
  - Cloudflare Quick Tunnel enabled by default (set `ENABLE_CLOUDFLARE_TUNNEL=0` to disable)
  - Registers `comfyui.service` and `comfyui-tunnel.service` in `systemd` so both auto-start after stopping/starting the GPU instance (falls back to `nohup` in container environments without `systemd`)
  - Installs `/usr/local/bin/comfy-url` to print the current Cloudflare tunnel URL anytime

## Files

| File | Purpose |
| --- | --- |
| `bootstrap_comfyui.sh` | All-in-one setup script (installs everything, configures `systemd`, and installs `comfy-url`, `civitdl`, `comfy-models`, & `comfy-nodes`) |
| `models.yaml` | Declarative model packs (Hugging Face, CivitAI, or direct URLs) pulled via `-init <pack>` or `comfy-models` |
| `comfy-models` | Standalone CLI to list/pull model packs from `models.yaml` |
| `nodes.yaml` | Declarative custom node packs (GitHub URLs or ComfyUI Registry IDs) installed via `--nodes <pack>` or `comfy-nodes` |
| `comfy-nodes` | Standalone CLI to list/install custom node packs from `nodes.yaml` |
| `comfy.settings.json` | Persisted ComfyUI UI preferences (Nodes 2.0 + Nord color theme) merged into `ComfyUI/user/default/comfy.settings.json` |
| `civitdl` | Standalone CivitAI downloader (`curl` redirect/auth resolver + multi-connection `aria2c`) |
| `comfy-url` | Standalone copy of the helper installed to `/usr/local/bin/comfy-url` |
| `setup_systemd.sh` | Standalone script to add `systemd` auto-start services to an already-provisioned instance |

---

## Deploying to a New Instance

### Option 1: Stream directly from your Mac over SSH (recommended for private repos)

No need to copy files, use `nano`, or put GitHub credentials on the GPU instance:

```bash
ssh ubuntu@<INSTANCE_IP> 'bash -s' < bootstrap_comfyui.sh
```

### Option 2: Fetch from your private GitHub repo using a Personal Access Token (PAT)

On the GPU instance (or in your provider's startup script field):

```bash
curl -fsSL -H "Authorization: Bearer <YOUR_GITHUB_PAT>" \
  https://raw.githubusercontent.com/seanmurph/comfyui-bootstrap/main/bootstrap_comfyui.sh \
  | bash
```

### Option 3: Clone the repo on the instance

```bash
git clone https://github.com/seanmurph/comfyui-bootstrap.git
cd comfyui-bootstrap
./bootstrap_comfyui.sh
```

---

## Configuration (Environment Variables)

| Variable | Default | Description |
| --- | --- | --- |
| `ENABLE_CLOUDFLARE_TUNNEL` | `1` | Set to `0` to disable `cloudflared` and the Cloudflare Quick Tunnel |
| `ENABLE_SYSTEMD` | `1` | Set to `0` to skip `systemd` services and run via `nohup` |
| `HIGH_VRAM` | `0` | Set to `1` (or pass `--highvram`) to add `--highvram` (keeps models pinned in VRAM; best for 96 GB GPUs like RTX PRO 6000) |
| `DISABLE_DYNAMIC_VRAM` | `0` | Set to `1` (or pass `--disable-dynamic-vram`) to disable `comfy-aimdo` DynamicVRAM and use classic VRAM offloading (safe on 32 GB RTX 5090) |
| `ENABLE_SAGE_ATTENTION` | `0` | Set to `1` (or pass `--sage-attention`) to install SageAttention 2+ (`sm_120`) and pass `--use-sage-attention` |
| `SAGE_WHEEL_URL` | *(empty)* | Optional prebuilt SageAttention `.whl` URL (skips source compilation when using `--sage-attention`) |
| `ENABLE_FAST` | `0` | Set to `1` (or pass `--fast`) to pass `--fast fp16_accumulation` (customize via `FAST_FLAGS`) |
| `ENABLE_COMPILE_CACHE` | `0` | Set to `1` (or pass `--compile-cache`) to persist Triton & TorchInductor caches in `$COMFY_DIR/.cache` across reboots |
| `BLOCK_XFORMERS` | `0` | Set to `1` (or pass `--no-xformers`) to uninstall `xformers` if pulled in, protecting PyTorch `cu130` |
| `COMFY_ARGS` | *(empty)* | Extra CLI flags passed to ComfyUI `main.py` |
| `PORT` | `8188` | Port ComfyUI listens on |
| `TORCH_INDEX_URL` | `https://download.pytorch.org/whl/cu130` | PyTorch wheel index (CUDA 13.0 for Blackwell; override with e.g. `cu132` or `cu128` if needed) |
| `BASE_DIR` | `/workspace` (if writable) else `$HOME` | Parent directory where `ComfyUI/` is installed |
| `INIT_PACKS` | *(empty)* | Comma-separated pack name(s) from `models.yaml` to pull after install (same as `-init <pack>`) |
| `MODELS_CONFIG` | `./models.yaml` or `$COMFY_DIR/models.yaml` | Local path or URL to `models.yaml` |
| `INIT_NODES` | *(empty)* | Comma-separated custom node pack name(s) from `nodes.yaml` to install before starting ComfyUI (same as `--nodes <pack>`) |
| `NODES_CONFIG` | `./nodes.yaml` or `$COMFY_DIR/nodes.yaml` | Local path or URL to `nodes.yaml` |
| `CF_API_KEY` | *(empty)* | CivitAI API key (used for `civitai.com` URLs in `models.yaml` and saved to `comfyui-civit-auto-dl/config.json`) |
| `HF_TOKEN` | *(empty)* | Hugging Face token (used for gated `huggingface.co` URLs in `models.yaml` and saved to `comfyui-civit-auto-dl/config.json`) |

---

## Declarative Model Packs (`models.yaml` & `comfy-models`)

Define reusable model packs in `models.yaml` — each entry specifies `url`, `dest` (relative to `ComfyUI/models/`), and optional `filename`:

```yaml
MOSS_image:
  - url: https://huggingface.co/Comfy-Org/flux2-dev/resolve/main/split_files/vae/flux2-vae.safetensors
    dest: vae
    filename: flux2-vae.safetensors
  - url: https://civitai.com/api/download/models/123456
    dest: loras
    filename: my_style_lora.safetensors
```

- **CivitAI URLs** automatically route through `civitdl` (using `CF_API_KEY`).
- **Hugging Face URLs** automatically rewrite `/blob/` → `/resolve/` and use `HF_TOKEN` if set.
- **Already-downloaded files** are skipped automatically; partial downloads resume via `aria2c -c`.

### Pull packs during bootstrap

```bash
# From a cloned repo on the instance:
CF_API_KEY="..." HF_TOKEN="..." ./bootstrap_comfyui.sh -init MOSS_image
HF_TOKEN="..." ./bootstrap_comfyui.sh -init LTX_2_5

# Pull multiple packs at once:
./bootstrap_comfyui.sh -init MOSS_image,LTX_2_5

# Or while streaming over SSH (pointing to your raw models.yaml URL with GH_TOKEN):
ssh ubuntu@<INSTANCE_IP> \
  'GH_TOKEN="<PAT>" CF_API_KEY="..." HF_TOKEN="..." bash -s -- -init MOSS_image --models-file https://raw.githubusercontent.com/seanmurph/comfyui-bootstrap/main/models.yaml' \
  < bootstrap_comfyui.sh
```

### Pull packs anytime later on the instance

```bash
comfy-models list
comfy-models pull --dry-run MOSS_image
comfy-models pull MOSS_image
```

---

## Declarative Custom Node Packs (`nodes.yaml` & `comfy-nodes`)

`ComfyUI-Manager` and `comfyui-civit-auto-dl` are always installed automatically. For optional custom nodes, list either **GitHub URLs** or **ComfyUI Registry IDs** in `nodes.yaml`:

```yaml
default:
  - https://github.com/ltdrdata/ComfyUI-Impact-Pack
  - https://github.com/ltdrdata/ComfyUI-Impact-Subpack
  - https://github.com/chflame163/ComfyUI_LayerStyle
  - https://github.com/numz/ComfyUI-SeedVR2_VideoUpscaler
  - https://github.com/sorryhyun/ComfyUI-MOSS-Toolkit
  - https://github.com/cubiq/ComfyUI_essentials
```

- **GitHub URLs** are shallow-cloned into `ComfyUI/custom_nodes/`, their `requirements.txt` is installed via `uv` (preserving PyTorch `cu130`), and `install.py` is run when present.
- **ComfyUI Registry IDs** (plain names without `https://`) are automatically resolved via `https://api.comfy.org/nodes/<id>`.

### Install node packs during bootstrap

```bash
# From a cloned repo:
./bootstrap_comfyui.sh --nodes default -init MOSS_image

# Or piped via curl:
curl -fsSL "https://raw.githubusercontent.com/seanmurph/comfyui-bootstrap/main/bootstrap_comfyui.sh?$(date +%s)" \
  | bash -s -- --nodes default \
      --nodes-file https://raw.githubusercontent.com/seanmurph/comfyui-bootstrap/main/nodes.yaml
```

### Install node packs anytime later on the instance

```bash
comfy-nodes list
comfy-nodes install --dry-run default
comfy-nodes install default
sudo systemctl restart comfyui
```

Example with custom CUDA version:

```bash
ssh ubuntu@<INSTANCE_IP> 'TORCH_INDEX_URL=https://download.pytorch.org/whl/cu132 bash -s' < bootstrap_comfyui.sh
```

---

## Everyday Usage

### Get the Cloudflare Tunnel URL (after a reboot or anytime)

On the instance:
```bash
comfy-url
```

From your Mac (opens ComfyUI straight in your browser):
```bash
open "$(ssh ubuntu@<INSTANCE_IP> comfy-url)"
```

### Manage `systemd` services

```bash
sudo systemctl status comfyui comfyui-tunnel
sudo systemctl restart comfyui
tail -f ~/ComfyUI/comfyui.log
```

### Fast model downloads with `civitdl` (CivitAI) and `aria2c`

`bootstrap_comfyui.sh` installs `civitdl` to `/usr/local/bin/civitdl` automatically (or you can run `./civitdl` directly from this repo):

```bash
export CF_API_KEY="<your_civitai_api_key>"

# Download into current directory (auto-detects filename)
civitdl "https://civitai.com/api/download/models/123456"

# Download into a specific ComfyUI folder with an optional custom filename
civitdl -d ~/ComfyUI/models/checkpoints "https://civitai.com/api/download/models/123456" my_model.safetensors
```

For direct non-CivitAI URLs (e.g. Hugging Face):

```bash
aria2c -x 16 -s 16 -k 1M -d ~/ComfyUI/models/checkpoints -o model.safetensors "<MODEL_URL>"
```
