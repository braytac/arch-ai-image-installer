#!/usr/bin/env bash
# Installs SwarmUI + ComfyUI (AMD/ROCm) with image models on Arch Linux / CachyOS.
# Run it as a regular user; it asks for sudo only for pacman.
set -euo pipefail

NAME=ai-images
# earlier versions of this script used "ai-imagenes": keep using it if present
[[ -d $HOME/.local/share/ai-imagenes ]] && NAME=ai-imagenes
BASE="$HOME/.local/share/$NAME"      # everything lives here (caches included)
STATE="$HOME/.local/state/$NAME"     # packages installed by this script
APP="$BASE/SwarmUI"
COMFY="$APP/dlbackend/ComfyUI"
UNIT="$HOME/.config/systemd/user/swarmui.service"
DESKTOP="$HOME/.local/share/applications/swarmui.desktop"
URL="http://127.0.0.1:7801"
TORCH_INDEX="https://download.pytorch.org/whl/rocm7.2"
HF="https://huggingface.co"
PKGS=(git curl python311 dotnet-sdk-8.0 aspnet-runtime-8.0 dotnet-sdk-10.0 aspnet-runtime-10.0)

export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_GENERATE_ASPNET_CERTIFICATE=false
export DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK=1 PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo -e "\n==> $*"; }

show_help() {
cat <<'T'
┌────────────────────┬─────────────────────────────────────────┬──────────────────────────┬─────────────────────────────────────┐
│       Model        │                 Best for                │      On 16 GB VRAM       │               License               │
├────────────────────┼─────────────────────────────────────────┼──────────────────────────┼─────────────────────────────────────┤
│ Z-Image Turbo      │ Daily use, fast (8 steps), good realism │ Fits well                │ Apache 2.0, free                    │
├────────────────────┼─────────────────────────────────────────┼──────────────────────────┼─────────────────────────────────────┤
│ FLUX 3 Image Klein │ Higher quality                          │ Tight, quantized version │ Free if revenue is under $5M a year │
├────────────────────┼─────────────────────────────────────────┼──────────────────────────┼─────────────────────────────────────┤
│ FLUX.2 klein 4B    │ Lightweight alternative                 │ Barely fits              │ Apache 2.0, free                    │
└────────────────────┴─────────────────────────────────────────┴──────────────────────────┴─────────────────────────────────────┘
T
cat <<T

Usage: $(basename "$0") OPTION
  --install zimage   Install Z-Image Turbo      (model download: ~18 GB)
  --install flux3    Install FLUX 3 Image Klein (~11 GB, needs a Hugging Face token)
  --install klein    Install FLUX.2 klein 4B    (~14 GB)
  --start            Start the service and open the browser
  --stop             Stop the service
  --uninstall        Remove everything installed by this script

The first installation also downloads the engine (~20 GB on disk).
Run --install again to add more models.
T
}

# download URL DESTINATION [token]
download() {
    local url=$1 dest=$2 token=${3:-}
    [[ -f $dest ]] && { echo "Already present: $(basename "$dest")"; return; }
    mkdir -p "$(dirname "$dest")"
    info "Downloading $(basename "$dest")"
    if [[ -n $token ]]; then
        # the token goes through a file descriptor, so it is not visible in the process list
        curl -fL --progress-bar -C - --retry 3 -H @<(printf 'Authorization: Bearer %s\n' "$token") -o "$dest.part" "$url"
    else
        curl -fL --progress-bar -C - --retry 3 -o "$dest.part" "$url"
    fi
    mv "$dest.part" "$dest"
}

install_packages() {
    pacman -T "${PKGS[@]}" >/dev/null && return 0   # nothing missing
    info "Installing system packages (your sudo password will be requested)"
    mkdir -p "$STATE"
    # CachyOS has all of them in its repositories; on Arch, python311 is only in the AUR
    local p repo=() aur=() helper=""
    for p in "${PKGS[@]}"; do
        if pacman -Si "$p" &>/dev/null; then repo+=("$p")
        elif ! pacman -Qq "$p" &>/dev/null; then aur+=("$p"); fi
    done
    if (( ${#aur[@]} )); then
        helper=$(command -v yay || command -v paru) \
            || die "yay or paru is required to install from the AUR: ${aur[*]}"
    fi
    local before after failed=0
    before=$(pacman -Qq | sort)
    sudo pacman -S --needed "${repo[@]}" || failed=1
    if (( !failed && ${#aur[@]} )); then
        info "From the AUR: ${aur[*]} (built from source, takes a few minutes)"
        "$helper" -S --needed "${aur[@]}" || failed=1
    fi
    after=$(pacman -Qq | sort)
    # record only what was NOT installed before (dependencies included), even on failure
    { cat "$STATE/packages" 2>/dev/null || true
      comm -13 <(echo "$before") <(echo "$after"); } | sed '/^$/d' | sort -u > "$STATE/packages.new"
    mv "$STATE/packages.new" "$STATE/packages"
    (( !failed )) || die "Package installation failed. On a 404 error, update first with: sudo pacman -Syu"
}

# Whatever .NET, pip, ComfyUI, etc. write stays inside $BASE
isolated() {
    env HOME="$BASE/home" XDG_CACHE_HOME="$BASE/home/.cache" \
        XDG_CONFIG_HOME="$BASE/home/.config" XDG_DATA_HOME="$BASE/home/.local/share" "$@"
}

install_engine() {
    mkdir -p "$BASE/home"
    if [[ ! -d $APP/.git ]]; then
        info "Downloading SwarmUI"
        git clone https://github.com/mcmonkeyprojects/SwarmUI "$APP"
    fi
    if [[ ! -d $COMFY/.git ]]; then
        info "Downloading ComfyUI"
        git clone https://github.com/comfyanonymous/ComfyUI "$COMFY"
    fi
    if [[ ! -f $BASE/.comfy-ok ]]; then
        info "Installing PyTorch for AMD (several GB, takes a while)"
        isolated python3.11 -m venv "$COMFY/venv"
        isolated "$COMFY/venv/bin/python" -m pip install --no-cache-dir torch torchvision torchaudio --index-url "$TORCH_INDEX"
        isolated "$COMFY/venv/bin/python" -m pip install --no-cache-dir -r "$COMFY/requirements.txt"
        isolated "$COMFY/venv/bin/python" -c 'import torch,sys; ok=torch.cuda.is_available(); print("GPU:", torch.cuda.get_device_name(0) if ok else "NOT DETECTED"); sys.exit(not ok)' \
            || die "PyTorch cannot see the AMD GPU"
        touch "$BASE/.comfy-ok"
    fi
    if [[ ! -f $APP/src/bin/live_release/SwarmUI.dll ]]; then
        info "Building SwarmUI"
        ( cd "$APP" && isolated dotnet build src/SwarmUI.csproj --configuration Release -o ./src/bin/live_release
          git rev-parse HEAD > src/bin/last_build )
    fi
    # Initial configuration, so the web setup wizard is skipped
    mkdir -p "$APP/Data"
    [[ -f $APP/Data/Settings.fds ]] || printf 'IsInstalled: true\n' > "$APP/Data/Settings.fds"
    [[ -f $APP/Data/Backends.fds ]] || cat > "$APP/Data/Backends.fds" <<'F'
0:
    type: comfyui_selfstart
    title: ComfyUI
    enabled: true
    settings:
        StartScript: dlbackend/ComfyUI/main.py
        AutoUpdate: false
        EnablePreviews: true
F
}

install_model() {
    local m="$APP/Models" z="$HF/Comfy-Org/z_image_turbo/resolve/main/split_files"
    local flux2vae="$HF/Comfy-Org/flux2-dev/resolve/main/split_files/vae/flux2-vae.safetensors"
    case $1 in
    zimage)
        download "$z/diffusion_models/z_image_turbo_bf16.safetensors" "$m/diffusion_models/z_image_turbo_bf16.safetensors"
        download "$z/text_encoders/qwen_3_4b_fp8_mixed.safetensors"   "$m/text_encoders/qwen_3_4b.safetensors"
        download "$z/vae/ae.safetensors"                              "$m/VAE/Flux/ae.safetensors"
        ;;
    klein)
        download "$HF/Comfy-Org/flux2-klein-4B/resolve/main/split_files/diffusion_models/flux-2-klein-4b.safetensors" "$m/diffusion_models/flux-2-klein-4b.safetensors"
        download "$z/text_encoders/qwen_3_4b_fp8_mixed.safetensors" "$m/text_encoders/qwen_3_4b.safetensors"
        download "$flux2vae" "$m/VAE/Flux/flux2-vae.safetensors"
        ;;
    flux3)
        local f="$m/diffusion_models/flux3-image-klein-int8-convrot.safetensors" token=${HF_TOKEN:-}
        if [[ ! -f $f ]]; then
            if [[ -z $token ]]; then
                echo "FLUX 3 is a gated model:"
                echo " 1. Accept the license at $HF/black-forest-labs/flux-3-image-klein-comfy"
                echo " 2. Create a read token at $HF/settings/tokens"
                read -rsp "Paste the token (not shown, not saved): " token; echo
            fi
            [[ -n $token ]] || die "FLUX 3 cannot be downloaded without a token"
            download "$HF/black-forest-labs/flux-3-image-klein-comfy/resolve/main/diffusion_models/flux3-image-klein-int8-convrot.safetensors" "$f" "$token" \
                || die "Download refused: check the token and that you accepted the license"
        fi
        download "$HF/Comfy-Org/Qwen3-VL/resolve/main/text_encoders/qwen3vl_4b_fp8_scaled.safetensors" "$m/text_encoders/qwen3vl_4b.safetensors"
        download "$flux2vae" "$m/VAE/Flux/flux2-vae.safetensors"
        ;;
    esac
}

create_service() {
    mkdir -p "$(dirname "$UNIT")" "$(dirname "$DESKTOP")"
    cat > "$UNIT" <<U
[Unit]
Description=SwarmUI (local image generation)

[Service]
WorkingDirectory=$APP
Environment="HOME=$BASE/home"
Environment="XDG_CACHE_HOME=$BASE/home/.cache"
Environment="XDG_CONFIG_HOME=$BASE/home/.config"
Environment="XDG_DATA_HOME=$BASE/home/.local/share"
Environment=DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK=1
Environment=DOTNET_GENERATE_ASPNET_CERTIFICATE=false PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_CACHE_DIR=1
ExecStart=/usr/bin/bash "$APP/launch-linux.sh" --launch_mode none --host 127.0.0.1 --port 7801
Restart=on-failure
U
    cat > "$DESKTOP" <<D
[Desktop Entry]
Type=Application
Name=SwarmUI (AI images)
Exec="$(realpath "$0")" --start
Icon=applications-graphics
Categories=Graphics;
Terminal=false
D
    systemctl --user daemon-reload
}

# preset NAME MODEL STEPS  (CFG 1). Created only once: if you delete it, it stays deleted.
preset() {
    local name=$1 model=$2 steps=$3 marker="$BASE/.preset-$1" session
    [[ -f $APP/Models/diffusion_models/$model.safetensors && ! -f $marker ]] || return 0
    session=$(curl -sf -H 'Content-Type: application/json' -d '{}' "$URL/API/GetNewSession" \
        | sed -n 's/.*"session_id": *"\([^"]*\)".*/\1/p') || return 0
    local body
    body=$(printf '{"session_id":"%s","title":"%s","description":"Recommended settings","param_map":{"model":"%s","steps":"%s","cfgscale":"1"}}' \
        "$session" "$name" "$model" "$steps")
    if curl -sf -H 'Content-Type: application/json' -d "$body" "$URL/API/AddNewPreset" | grep -E '"success"|already exists' >/dev/null; then
        touch "$marker"
    else
        echo "Warning: could not create the preset '$name'" >&2
    fi
}

# SwarmUI applies the preset named "default" automatically on page load
create_presets() {
    local n m p
    while IFS='|' read -r n m p; do
        preset "$n" "$m" "$p"
        [[ -f $APP/Models/diffusion_models/$m.safetensors ]] && preset default "$m" "$p"
    done <<'L'
Z-Image Turbo|z_image_turbo_bf16|8
FLUX 3 Klein|flux3-image-klein-int8-convrot|8
FLUX.2 klein 4B|flux-2-klein-4b|8
L
    return 0
}

# ComfyUI loads more slowly than the web UI: wait for both
engine_ready() {
    local id
    id=$(systemctl --user show -p InvocationID --value swarmui.service)
    journalctl --user _SYSTEMD_INVOCATION_ID="$id" -o cat 2>/dev/null \
        | grep -E 'Self-Start ComfyUI-[0-9]+ on port [0-9]+ started' >/dev/null
}

# Fixes for the templates in the Comfy Workflow tab
apply_fixes() {
    local vae="$APP/Models/VAE"
    # templates look for the VAE in the root folder, not in Flux/
    for f in ae.safetensors flux2-vae.safetensors; do
        [[ -f $vae/Flux/$f && ! -e $vae/$f ]] && ln -s "Flux/$f" "$vae/$f"
    done
    # use the latest ComfyUI frontend (the one pinned by SwarmUI is older).
    # Only while the service is stopped: SwarmUI rewrites this file on shutdown
    if ! systemctl --user -q is-active swarmui.service \
        && [[ -f $APP/Data/Backends.fds ]] && ! grep -q 'FrontendVersion:' "$APP/Data/Backends.fds"; then
        sed -i 's/^\( *\)StartScript:.*/&\n\1FrontendVersion: Latest/' "$APP/Data/Backends.fds"
    fi
    return 0
}

start() {
    [[ -f $UNIT ]] || die "Not installed. Use --install"
    apply_fixes
    systemctl --user start swarmui.service
    info "Waiting for the engine to be ready (slower the first time)"
    for _ in $(seq 150); do
        if curl -sf -o /dev/null "$URL" && engine_ready; then
            create_presets
            xdg-open "$URL" >/dev/null 2>&1 || true
            echo "Ready: $URL"; return
        fi
        sleep 2
    done
    die "No response. Check the log: journalctl --user -u swarmui -e"
}

install_all() {
    case ${1:-} in zimage|flux3|klein) ;; *) die "Choose a model: zimage, flux3 or klein" ;; esac
    mkdir -p "$BASE"
    local free_gb; free_gb=$(df --output=avail -BG "$BASE" | tail -1 | tr -dc 0-9)
    local min_gb=45
    [[ -f $BASE/.comfy-ok ]] && min_gb=20   # engine already there: only the model is needed
    (( free_gb >= min_gb )) || die "At least $min_gb GB of free space needed ($free_gb available)"
    [[ -r /dev/kfd && -w /dev/kfd ]] || die "No access to /dev/kfd (AMD GPU)"
    install_packages
    install_engine
    install_model "$1"
    create_service
    systemctl --user stop swarmui.service
    start
    echo "To switch models, pick its preset in the SwarmUI Presets tab."
}

uninstall() {
    echo "This will delete: $BASE (program, models, caches and settings),"
    echo "the service, the menu entry and these packages installed by the script:"
    cat "$STATE/packages" 2>/dev/null || echo "(none)"
    read -rp "Continue? [y/N] " r; [[ $r == [yY] ]] || { echo "Cancelled"; return; }

    systemctl --user stop swarmui.service 2>/dev/null || true
    rm -f "$UNIT" "$DESKTOP"
    systemctl --user daemon-reload || true

    if [[ -d $APP/Output ]]; then
        read -rp "Keep the images you generated? [Y/n] " r
        if [[ $r != [nN] ]]; then
            local backup; backup="$HOME/ai-images-$(date +%Y%m%d-%H%M%S)"
            mv "$APP/Output" "$backup"; echo "Saved in $backup"
        fi
    fi
    rm -rf -- "$BASE"

    if [[ -s $STATE/packages ]]; then
        local p remove=() cache=()
        while read -r p; do
            pacman -Qq "$p" &>/dev/null || continue
            remove+=("$p")
            local ver; ver=$(pacman -Q "$p" | awk '{print $2}')
            cache+=(/var/cache/pacman/pkg/"$p-$ver"-*)
        done < "$STATE/packages"
        if (( ${#remove[@]} )); then
            # pacman asks for confirmation and refuses if another program needs one of them
            sudo pacman -Rns "${remove[@]}" \
                || die "pacman could not remove the packages. The list is still in $STATE/packages"
            sudo rm -f -- "${cache[@]}"
            # AUR build leftovers, only for packages installed by this script
            for p in "${remove[@]}"; do
                rm -rf -- "$HOME/.cache/yay/$p" "$HOME/.cache/paru/clone/$p"
            done
        fi
    fi
    rm -rf -- "$STATE"
    echo "Uninstalled."
}

[[ $EUID -ne 0 ]] || die "Do not run as root or with sudo; it will ask for your password"
case ${1:-} in
    "")            show_help ;;
    -h|--help)     show_help ;;
    --install)     install_all "${2:-}" ;;
    --start)       start ;;
    --stop)        systemctl --user stop swarmui.service && echo "Stopped" ;;
    --uninstall)   uninstall ;;
    *)             show_help; die "Unknown option: $1" ;;
esac
