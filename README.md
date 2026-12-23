# Stackwatch

Stackwatch is a Windows desktop tool for Portainer. It checks which stacks actually have newer images, then updates only the stacks you choose.

Portainer can mark a stack as outdated even when the running digest already matches the registry, or when an image is pinned in Compose. Stackwatch compares registry digests with the local image, so a false outdated status does not trigger an update.

## Features

- Digest-based update checks through the Portainer API
- Support for floating tags, pinned `@sha256` images, and Compose variables such as `${IMMICH_VERSION:-release}`
- Optional service exclusions inside a stack
- First-run setup wizard for the Portainer URL, API token, and watched stacks
- WPF interface with system, light, and dark themes
- English and Russian UI
- Progress log, image pull progress, and one-stack-at-a-time redeploy
- Console mode for check, update, and force update

Updates start only after you confirm them.

## Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1
- Portainer with an API token
- Docker stacks managed by Portainer

## Quick start

1. Clone or download this repository.
2. Run `Start-Stackwatch.bat`.
3. On first launch, enter the Portainer URL and API token.
4. Select the stacks you want to watch.
5. Click **Check**, then update only the stacks that need it.

The API token stays in `secrets\token` on this machine. Local settings are created on first launch and are not part of the repository.

## GUI

`Start-Stackwatch.bat` opens the Stackwatch window without a console.

- **Check** compares watched stacks with the registry
- **Update outdated** redeploys stacks whose digest has moved
- **Force update** redeploys stacks even if they are already current
- Select rows to switch the actions to **Update selected** and **Force selected**
- **Settings** can change the URL, token, watched stacks, and excluded services

Pinned images are reported as pinned. Excluded services do not make a stack outdated.

## Console

```bat
Start-Stackwatch.Console.bat
Start-Stackwatch.Console.bat check
Start-Stackwatch.Console.bat force
Start-Stackwatch.Console.bat plex
Start-Stackwatch.Console.bat check plex
```

- No arguments: check watched stacks and offer to update the outdated ones
- `check`: check only
- `force`: offer to redeploy every watched stack
- A stack name limits the command to that stack

Console mode asks for confirmation before any update.

## How update detection works

1. Stackwatch reads the stack Compose file from Portainer.
2. Images pinned with `@sha256:...` are checked against that pin.
3. Floating tags are compared with every local `RepoDigest`, not only the first one.
4. Image names such as `redis:6.2-alpine` and `docker.io/redis:6.2-alpine` are treated as the same image.
5. Portainer `images_status` is shown only as extra context.

If a digest already matches, Stackwatch leaves the stack alone even when Portainer still shows it as outdated.

## Local files

These files are created on the machine that runs Stackwatch:

| Path | Purpose |
| --- | --- |
| `config\settings.json` | Portainer URL and ignored images |
| `config\stacks.json` | Watched stacks and excluded services |
| `config\ui.json` | Theme, language, and progress-log visibility |
| `secrets\token` | Portainer API token |
| `logs\stackwatch.log` | Check and update log |

Keep the token private. Do not commit `secrets\`, `logs\`, or local config files.

## Project layout

```text
Start-Stackwatch.bat
Start-Stackwatch.Console.bat
src\Stackwatch.Engine.ps1
src\Stackwatch.Gui.ps1
assets\stackwatch.ico
assets\stackwatch.png
```

`Stackwatch.Engine.ps1` talks to Portainer and decides whether a stack needs an update. `Stackwatch.Gui.ps1` is the desktop window.
