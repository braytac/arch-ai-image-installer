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

new_session() {
    curl -sf -H 'Content-Type: application/json' -d '{}' "$URL/API/GetNewSession" \
        | sed -n 's/.*"session_id": *"\([^"]*\)".*/\1/p'
}

# preset NAME MODEL STEPS  (CFG 1). Created only once: if you delete it, it stays deleted.
preset() {
    local name=$1 model=$2 steps=$3 marker="$BASE/.preset-$1" session
    [[ -f $APP/Models/diffusion_models/$model.safetensors && ! -f $marker ]] || return 0
    session=$(new_session) || return 0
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

# Prints the ComfySaveWorkflow request: a workflow for the Simple tab that combines two images with Klein.
# SwarmUI needs three views of it: the editor graph, the API prompt and the list of input fields.
klein_workflow_json() {
    python3.11 -I - "$1" <<'P'
import json, sys
# id: (type, position, fixed values, connected inputs {name: (node, slot, type)}, outputs)
nodes = {}
def add(i, kind, pos, values, links, outs):
    nodes[i] = (kind, pos, values, links, outs)
def field(i, kind, pos, values, out):
    add(i, "SwarmInput" + kind, pos, {**values, "description": values.get("description", "")}, {"group": (1, 0, "GROUP")}, out)

add(1, "SwarmInputGroup", (0, 0), dict(title="Klein", open_by_default=True, description="", order_priority=0, is_advanced=False, can_shrink=False), {}, ["GROUP"])
def text(title, value, prio, raw):
    return dict(title=title, value=value, view_type="prompt", description="Refer to them as \"image 1\" and \"image 2\".", order_priority=prio, is_advanced=False, raw_id=raw)
def image(title, prio, raw):
    return dict(title=title, value="(Do Not Set Me)", auto_resize=False, description="", order_priority=prio, is_advanced=False, raw_id=raw, image="example.png")
def number(title, value, step, low, high, view, prio, adv, raw):
    return dict(title=title, value=value, step=step, min=low, max=high, view_max=high, view_type=view, description="", order_priority=prio, is_advanced=adv, raw_id=raw)
field(2, "Text", (300, 0), text("Prompt", "The subject from image 1 in the place shown in image 2", 0, "prompt"), ["STRING"])
field(3, "Image", (300, 300), image("Image 1", 1, "kleinimageone"), ["IMAGE", "MASK"])
field(4, "Image", (300, 700), image("Image 2", 2, "kleinimagetwo"), ["IMAGE", "MASK"])
field(5, "Integer", (300, 1100), number("Width", 1024, 16, 256, 2048, "pot_slider", 3, False, "kleinwidth"), ["INT"])
field(6, "Integer", (300, 1450), number("Height", 1024, 16, 256, 2048, "pot_slider", 4, False, "kleinheight"), ["INT"])
field(7, "Integer", (300, 1800), number("Steps", 8, 1, 1, 50, "slider", 5, False, "kleinsteps"), ["INT"])
field(8, "Integer", (300, 2150), number("Seed", -1, 1, -1, 2147483647, "seed", 6, False, "kleinseed"), ["INT"])
add(10, "UNETLoader", (750, 0), dict(unet_name="flux-2-klein-4b.safetensors", weight_dtype="default"), {}, ["MODEL"])
add(11, "CLIPLoader", (750, 150), dict(clip_name="qwen_3_4b.safetensors", type="flux2", device="default"), {}, ["CLIP"])
add(12, "VAELoader", (750, 330), dict(vae_name="Flux/flux2-vae.safetensors"), {}, ["VAE"])
add(13, "CLIPTextEncode", (1100, 0), {}, {"clip": (11, 0, "CLIP"), "text": (2, 0, "STRING")}, ["CONDITIONING"])
cond = 13
for n, src in enumerate((3, 4)):
    b, y = 14 + n * 3, 300 + n * 400
    add(b, "ImageScaleToTotalPixels", (750, y + 150), dict(upscale_method="lanczos", megapixels=1.0, resolution_steps=16), {"image": (src, 0, "IMAGE")}, ["IMAGE"])
    add(b + 1, "VAEEncode", (1100, y), {}, {"pixels": (b, 0, "IMAGE"), "vae": (12, 0, "VAE")}, ["LATENT"])
    add(b + 2, "ReferenceLatent", (1350, y), {}, {"conditioning": (cond, 0, "CONDITIONING"), "latent": (b + 1, 0, "LATENT")}, ["CONDITIONING"])
    cond = b + 2
size = {"width": (5, 0, "INT"), "height": (6, 0, "INT")}
add(20, "BasicGuider", (1650, 0), {}, {"model": (10, 0, "MODEL"), "conditioning": (cond, 0, "CONDITIONING")}, ["GUIDER"])
add(21, "KSamplerSelect", (1650, 120), dict(sampler_name="euler"), {}, ["SAMPLER"])
add(22, "Flux2Scheduler", (1650, 250), {}, {"steps": (7, 0, "INT"), **size}, ["SIGMAS"])
add(23, "RandomNoise", (1650, 430), {}, {"noise_seed": (8, 0, "INT")}, ["NOISE"])
add(24, "EmptyFlux2LatentImage", (1650, 570), dict(batch_size=1), size, ["LATENT"])
add(25, "SamplerCustomAdvanced", (2000, 0), {}, {"noise": (23, 0, "NOISE"), "guider": (20, 0, "GUIDER"), "sampler": (21, 0, "SAMPLER"), "sigmas": (22, 0, "SIGMAS"), "latent_image": (24, 0, "LATENT")}, ["LATENT", "LATENT"])
add(26, "VAEDecode", (2300, 0), {}, {"samples": (25, 0, "LATENT"), "vae": (12, 0, "VAE")}, ["IMAGE"])
add(200, "SwarmSaveImageWS", (2500, 0), dict(bit_depth="8bit"), {"images": (26, 0, "IMAGE")}, [])

# inputs that are widgets fed by a connection still take a place in widgets_values
WIDGETS = {"CLIPTextEncode": [("text", "")], "Flux2Scheduler": [("steps", 8), ("width", 1024), ("height", 1024)],
           "RandomNoise": [("noise_seed", 0), (None, "fixed")], "EmptyFlux2LatentImage": [("width", 1024), ("height", 1024), ("batch_size", 1)]}
TYPES = {"Text": "text", "Image": "image", "Integer": "integer"}
prompt, params, graph, links = {}, {}, [], []
for order, (i, (kind, pos, values, conns, outs)) in enumerate(nodes.items()):
    inputs = {**values, **{k: [str(v[0]), v[1]] for k, v in conns.items()}}
    if kind.startswith("SwarmInput") and kind != "SwarmInputGroup":
        raw, t = values["raw_id"], TYPES[kind[10:]]
        ref = "${%s:%s}" % (raw, values["value"])
        inputs["value"] = "%%_COMFYFIXME_" + ref + "_ENDFIXME_%%" if t == "integer" else ref
        params[raw] = dict(name=values["title"], id=raw, type=t, subtype=None, description=values["description"],
            default="" if t == "image" else values["value"], values=None, view_type=values.get("view_type"),
            min=values.get("min", 0), max=values.get("max", 0), view_max=values.get("view_max", 0), step=values.get("step", 0),
            visible=True, toggleable=False, priority=values["order_priority"], advanced=values["is_advanced"], feature_flag=None,
            do_not_save=False, revalueGetter=None, no_popover=not values["description"],
            group=dict(name="Klein", id="klein", open=True, priority=0, advanced=False, can_shrink=False, toggles=False))
        if t == "image":
            params[raw].update(image_should_resize=False, image_always_b64=True)
    api_kind = kind
    if kind == "SwarmInputImage":
        # that node silently falls back to a sample picture when the user's image is missing; this one fails instead
        api_kind, inputs = "SwarmLoadImageB64", {"image_base64": "${%s:}" % values["raw_id"]}
    prompt[str(i)] = {"inputs": inputs, "class_type": api_kind, "_meta": {"title": values.get("title", kind)}}
    widgets = WIDGETS.get(kind, list(values.items()))
    sockets = []
    for slot, (name, (src, src_slot, t)) in enumerate(conns.items()):
        links.append([len(links) + 1, src, src_slot, i, slot, t])
        socket = {"name": name, "type": t, "link": len(links)}
        if name in dict(widgets):
            socket["widget"] = {"name": name}
        sockets.append(socket)
    graph.append(dict(id=i, type=kind, pos=list(pos), size=[320, 100], flags={}, order=order, mode=0, inputs=sockets,
        outputs=[{"name": t, "type": t, "links": [], "slot_index": n} for n, t in enumerate(outs)],
        properties={"Node name for S&R": kind}, widgets_values=[v for _, v in widgets]))
by_id = {n["id"]: n for n in graph}
for link in links:
    by_id[link[1]]["outputs"][link[2]]["links"].append(link[0])
workflow = dict(last_node_id=200, last_link_id=len(links), nodes=graph, links=links, groups=[], config={}, extra={}, version=0.4)
print(json.dumps(dict(session_id=sys.argv[1], name="Klein - Combine two images", workflow=json.dumps(workflow), prompt=json.dumps(prompt),
    custom_params=json.dumps(params), param_values="{}", image="clear", enable_in_simple=True,
    description="Combines two of your images with FLUX.2 klein 4B. Both images are required.")))
P
}

# Example for the Simple tab (the bundled "Basic SDXL" only works with full checkpoints).
# Created only once: if you delete it, it stays deleted.
create_klein_workflow() {
    local marker="$BASE/.workflow-klein" session
    [[ -f $APP/Models/diffusion_models/flux-2-klein-4b.safetensors && ! -f $marker ]] || return 0
    session=$(new_session) || return 0
    if klein_workflow_json "$session" \
        | curl -sf -H 'Content-Type: application/json' --data-binary @- "$URL/API/ComfySaveWorkflow" | grep '"success"' >/dev/null; then
        touch "$marker"
    else
        echo "Warning: could not create the Klein example for the Simple tab" >&2
    fi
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
            create_klein_workflow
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
