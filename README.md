# ae-mcp-installer

Easy Windows installer that connects **Adobe After Effects** to **Claude Desktop** using [after-effects-mcp](https://github.com/DaxPerera/after-effects-mcp).

## Requirements

- Windows 10 or 11
- Adobe After Effects 2022 or later, opened at least once
- [Claude Desktop](https://claude.ai/download), downloaded from that page (the Microsoft Store version is not supported)

If one of these is missing, the installer says what to do and stops before changing anything.

## Install

1. Download `ae-mcp-installer.zip` from [Releases](https://github.com/wizley9999/ae-mcp-installer/releases) (not **Source code**, which cannot be installed)
2. Right-click the zip > **Properties** > check **Unblock** > **OK**
3. Extract it, double-click `install.cmd` and follow the instructions

To use it, keep **Window > mcp-bridge-auto.jsx** open in After Effects and ask Claude something like:

> Create a 1920x1080 30fps composition with a text layer that says Hello

## What it does

1. Checks for After Effects 2022+ and Claude Desktop
2. Lets you choose your After Effects from the versions that were opened before
3. Waits until After Effects is closed
4. Copies the `mcp-bridge-auto.jsx` panel into that version (asks for administrator rights)
5. Turns on **Allow Scripts to Write Files and Access Network** in its newest settings folder, after making a `.bak` copy
6. Opens the bundled extension in Claude, where you click **Install**
7. Opens After Effects and waits for a real answer from the panel

## Troubleshooting

- **Something stopped halfway**: run `install.cmd` again. It is safe to run more than once.
- **You want to see what is missing**: run `install.cmd -Doctor`. It checks the setup without changing anything.
- **It stopped working after an After Effects update**: the update may not have kept your settings. Open After Effects once, close it and run `install.cmd` again.
- **You want to use another After Effects version too**: run `install.cmd` again and choose it.
- **Claude shows no install window**: sign in to Claude first. If it still does not appear, press any key in the installer window to open it again. You can also open **Settings > Extensions** in Claude and drag `after-effects.mcpb` onto the page.
- **You used the older installer that needed Node.js**: remove `AfterEffectsMCP` from `claude_desktop_config.json` yourself. That connection cannot reach the new panel.
- **Commands do nothing in After Effects**: make sure the panel is open and **Auto-run commands** is checked. The panel tells you if the scripting permission is off.

## Changes to after-effects-mcp

- The server and the panel exchange files in `%USERPROFILE%\.ae-mcp-bridge` instead of `Documents`, which OneDrive can move
- The panel reads commands as UTF-8, so non-English text is not garbled
- The panel explains how to allow scripts when the permission is off, and connects by itself afterwards
- Every command has an id, so an answer is never mistaken for the answer to an earlier command
- Commands sent quickly one after another no longer replace each other, and one that cannot be marked as running is not repeated

## Credits

Based on [after-effects-mcp](https://github.com/DaxPerera/after-effects-mcp) by DaxPerera (formerly Dakkshin), MIT License.

Not affiliated with Adobe or Anthropic.
