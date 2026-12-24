![local-data-mover: pack up your local Claude Code work, unpack it on the next PC](assets/banner.png)

[![tests on Windows PowerShell 5.1](https://github.com/the-tiger-dev/local-data-mover/actions/workflows/test.yml/badge.svg)](https://github.com/the-tiger-dev/local-data-mover/actions/workflows/test.yml)

A Claude Code skill that moves all your **local** work to another Windows PC: chats with full history, the desktop app's sidebar, memory, skills, and project folders from any drive. It also gives you a checklist of the plugins, MCP servers and extensions to reconnect. Nothing is uploaded.

> Unofficial community tool, not made or supported by Anthropic. Claude's local file format is undocumented and can change, so keep the old PC's data until you've checked the new one.

## Commands

Type these in a **local** Claude Code chat:

| Command | What it does |
|---|---|
| `use local-data-mover --export-all-local-data` | Old PC: shows what will be packed, then puts one zip on the Desktop |
| `use local-data-mover --import-all-local-data` | New PC: finds the zip, shows the plan, imports after your yes |
| `use local-data-mover --setup` | Compares skills, plugins, MCP servers and extensions with the old PC and helps you add what's missing |
| `use local-data-mover --verify` | After the restart: checks that every imported chat has its history and project folder |

![Four steps: export on the old PC, carry the zip over, import on the new PC, quit and reopen Claude](assets/steps.png)

## What it looks like

In the Claude desktop app, open the Code tab, choose **Local**, and type the command.

**Old PC: export**

![Claude desktop app: the user types the export command, Claude lists 24 chats and three projects, and the export is running](assets/live-export.png)

**New PC: import**

![Claude desktop app: the user types the import command, Claude shows where each project goes, the user says yes, and the import finishes](assets/live-import.png)

*Demo: the chat is recreated for this page. The numbers and folders come from running the tool on sample data.*

## Install

Do this on **both** PCs. In PowerShell:

```powershell
git clone https://github.com/the-tiger-dev/local-data-mover "$env:TEMP\ldm"
New-Item -ItemType Directory -Force "$env:USERPROFILE\.claude\skills" | Out-Null
Copy-Item "$env:TEMP\ldm\plugins\local-data-mover\skills\local-data-mover" "$env:USERPROFILE\.claude\skills\" -Recurse -Force
```

No git? Use **Code > Download ZIP** above and copy the folder `plugins/local-data-mover/skills/local-data-mover` into `C:\Users\<you>\.claude\skills\`.

As a plugin instead:

```
claude plugin marketplace add the-tiger-dev/local-data-mover
claude plugin install local-data-mover@local-data-mover
```

## Move to a new PC

1. **Old PC:** open a new local chat and type `use local-data-mover --export-all-local-data`.
2. Copy `claude-local-data_<date>.zip` from the Desktop to a USB drive.
3. **New PC:** install the Claude desktop app, sign in with the **same account**, install this skill, and send one message in a Code chat.
4. Plug in the USB drive and type `use local-data-mover --import-all-local-data`. The zip is found on the Desktop, in Downloads or at the top of any drive.
5. Quit Claude completely (tray icon > Quit), open it again, and type `use local-data-mover --verify`.

## When the new PC is different

![Examples: a project on E: goes to D:, a new username is applied, an existing folder is left alone, a Blender MCP server is listed to add](assets/drives.png)

| Situation | Result |
|---|---|
| Different Windows username | Folders and chats move to the new username |
| Old drive doesn't exist | The project goes to the drive with the most free space, or one you choose. If C: is the only drive, to `C:\Users\<you>\Claude Projects` |
| A folder with that name already exists | It's left alone; the imported one gets `-from-old-pc` |
| C: is almost full (red bar) | You see caches, temp files and possible leftovers of uninstalled apps, with sizes. Only what you pick is deleted |
| Import stops half way | Run it again; it continues |
| Different Claude account | It stops, because the chats would be hidden |

## Skills, plugins, MCP servers and extensions

Skills are copied. The rest needs a login, a key or an app on the new PC, so you get a list that already knows what's there. Example:

```
SETUP ALREADY HERE (2): skill deploy, mcp github (user)
SETUP TO ADD (3):
  plugin fmt@tools : someone/tools
  mcp blender (user) : uvx blender-mcp | INSTALL FIRST: uvx | INSTALL APP FIRST: blender
  mcp zap (user) : http https://mcp.example.com/s/<fill in>/mcp | user fills in: Authorization
```

Claude then goes through it with you. You type any keys yourself. Connectors added on claude.ai come back with your account.

## What isn't in the zip

- Your Claude login, `.claude.json`, and keys from your global MCP server settings.
- `node_modules`, `.venv` and similar folders that one command rebuilds.
- Whole home folders or drives. Desktop, Documents and Downloads only if you say yes.
- Chats that ran in the cloud (already in your account), and WSL, network or SSH project folders.
- The old `settings.json` comes along but isn't switched on, since it can run commands.

**The zip is not encrypted.** It holds your chats and project files, including `.env` files. Don't share it or commit it.

## Test

`tests/run-tests.ps1` plays an old PC and several new ones in a temp folder. `tests/real-paths.ps1` does a round trip on a real disk with very long paths. GitHub runs both on Windows PowerShell 5.1 on every push.

## License

[MIT](LICENSE)
