# arch-ai-image-installer

A Bash installer for **local AI image generation** on **Arch Linux / CachyOS** with an **AMD GPU**.
It sets up [SwarmUI](https://github.com/mcmonkeyprojects/SwarmUI) (web UI) on top of [ComfyUI](https://github.com/comfyanonymous/ComfyUI) with PyTorch for ROCm, downloads the model you choose, and runs it as a systemd user service.

## Requirements

- Arch Linux or CachyOS, updated (`sudo pacman -Syu`)
- AMD GPU supported by ROCm (NVIDIA and Intel are not supported)
- Model choices are meant for 16 GB of VRAM
- At least 45 GB of free disk space
- On Arch: `yay` or `paru` (with `base-devel`), because `python311` comes from the AUR

## Usage

Run it as a regular user, not with `sudo`.

```bash
./install-ai-images.sh                    # list models and options
./install-ai-images.sh --install zimage   # or: flux3, klein
./install-ai-images.sh --start            # start the service and open http://127.0.0.1:7801
./install-ai-images.sh --stop
./install-ai-images.sh --uninstall
```

Keep the script where it is after installing: the application menu entry points to it.

## Models

| Option   | Model              | Notes                                    | License                              |
|----------|--------------------|------------------------------------------|--------------------------------------|
| `zimage` | Z-Image Turbo      | Fast, good realism, text to image        | Apache 2.0                           |
| `flux3`  | FLUX 3 Image Klein | Gated: needs a Hugging Face read token   | Free under $5M yearly revenue        |
| `klein`  | FLUX.2 klein 4B    | Lightweight, accepts reference images    | Apache 2.0                           |

Check each model's license before using its output.

## Combining two images

With `klein` installed, the script adds an example to SwarmUI's **Simple** tab: **Klein - Combine two images**. Load both images, refer to them as "image 1" and "image 2" in the prompt, and press Generate.
It is created on `--install klein` or `--start`, only once: if you delete it, it stays deleted.
The bundled **Basic SDXL** example does not work with any of these models; it needs a full SDXL checkpoint in `Models/Stable-Diffusion`.

## Uninstall

`--uninstall` removes the program, models, caches, settings, service, menu entry and only the system packages that the script itself installed. It asks for confirmation and offers to keep your generated images.

## Status

Tested on CachyOS with a Radeon RX 9070 XT: installation, Z-Image Turbo and FLUX.2 klein 4B generation (including the two-image example).
**Not tested yet:** `--uninstall`, the `flux3` option, and plain Arch Linux.
