---
name: local-data-mover
description: Moves all local Claude Code data (chat history, desktop app sidebar, memory, skills and project folders on any drive, plus a checklist of plugins, MCP servers and extensions to reconnect) from one Windows PC to another as a single zip. Use it whenever the user writes "local-data-mover", "--export-all-local-data" or "--import-all-local-data", attaches a claude-local-data_*.zip, or wants to export, import, back up or shift their local Claude chats and projects to a new PC or laptop, in any language (such as "purane PC ki chats naye PC me lana hai").
compatibility: Windows 10 or 11, Claude Code (desktop app or terminal). Uses the built-in PowerShell, nothing to install.
---

# Local data mover

One script does all the work. Run it with the PowerShell that ships with Windows:

```
powershell -NoProfile -ExecutionPolicy Bypass -File "${CLAUDE_SKILL_DIR}/scripts/mover.ps1" <command> [options]
```

If the computer isn't Windows, or this is a cloud session, stop and say so: the data is on the user's own PC.

Talk to the user in their own language, in short plain sentences. They want this to feel like "export website, import website", so turn script output into a few clear lines instead of pasting it.

Use the script rather than copying Claude's files by hand. It keeps logins out of the zip, rewrites folder paths inside the chats and never overwrites. A hand copy gets those wrong in ways that hide chats.

Export and import can take many minutes with large projects. Run them in the background and check on the output, so a tool timeout can't cut them off.

## --export-all-local-data (old PC)

1. Run `scan`. It changes nothing.
2. Tell the user how many chats, which project folders and the total size.
   - `ASK USER` lines are general folders such as Desktop or Documents that a chat was once opened in. They may hold unrelated personal files, so name each one and ask whether to include it (`-Include "path;path"`).
   - If one project makes the export huge, offer to leave it out (`-Skip "path"`). Its chats still come along.
   - `node_modules` and similar folders are left out because one command rebuilds them. `-IncludeDeps` keeps them.
   - A `NOTE: runs from or uses` line means a local MCP server lives in a folder outside the export. If that is the user's own code, offer to add it with `-Include`.
   - If nothing needs a decision, go straight on. Typing the export command was the yes.
3. Run `export` with the same options. `-Out "D:\folder"` changes where the zip goes; the default is the Desktop.
4. Report the zip's name and place, plus anything under `NOT COPIED`. Then tell the user:
   - Copy the zip to the new PC with a USB drive. It isn't encrypted and holds private chats and `.env` files, so it shouldn't be shared or put online.
   - On the new PC, sign in to the Claude desktop app with the **same account**, install this skill, send one message in a Code chat, then write `use local-data-mover --import-all-local-data`.
   - Keep the old PC's data until the new one has been checked.

## --import-all-local-data (new PC)

Import only the user's own export. A zip from someone else could carry project hooks or skills that run commands, so if it isn't theirs, stop and explain.

1. Run `plan`. It finds the newest `claude-local-data_*.zip` on the Desktop, in Downloads or at the top of any drive, including USB. If the user attached a file or gave a path, pass `-Zip "path"`. Large zips don't need attaching.
2. Read the result:
   - **C: in the red, or `BLOCKED` for space**: do "Free up C:" below, then run `plan` again. If C: is only in the red and the user doesn't want to clean, the import can still run as long as nothing is `BLOCKED`.
   - **`DIFFERENT ACCOUNT`**: ask them to sign in with the old PC's account. Imported chats would be hidden otherwise.
   - **`CHAT CLEANUP`**: ask whether to raise `cleanupPeriodDays` in the settings file it names. On a yes, edit that one value before importing, because Claude deletes older terminal chats at its next start.
3. Show where each project will go. When the old drive doesn't exist here, the script picks the drive with the most free space; `-Drive D` picks another. A folder that already exists isn't mixed with the old one: the imported copy gets `-from-old-pc` in its name. Ask for a go-ahead once.
4. Run `import` with the same options. If it stops half way, run it again: it continues.
5. Report what was added and pass on:
   - `NOT SWITCHED ON`: old `settings.json` or `CLAUDE.md` that was set aside. Offer to go through it together. Point out any hooks, since those run commands.
   - `SETUP TO ADD`: go through "Reconnect the setup" below, before the restart.
   - `GIT WORKTREES MOVED`: run the repair command it names.
   - Projects need their packages installed again (such as `npm install`).
6. Ask the user to close Claude **completely** (tray icon near the clock > right-click > Quit) and open it again. The sidebar is only read at start-up. Don't close Claude yourself: that would end this chat before they've read the message.
7. After the restart, when they say `use local-data-mover --verify` or ask if it worked, run `verify` and name any chat with a problem.

If a chat is missing from the sidebar but `verify` finds it, `/resume` in the prompt box or `claude --resume` in the project folder opens it.

## Reconnect the setup

Skills are copied by the import. Plugins, MCP servers and desktop extensions are not switched on by copying: they need logins, keys or an app on this PC, and they run code. `setup` compares the old PC's list with this PC and prints what is `ALREADY HERE` and what is `TO ADD`. Connectors added on claude.ai aren't listed, because they return with the account login.

Show the `TO ADD` list, let the user pick what they still want, then work through it one item at a time:

- `INSTALL FIRST` or `INSTALL APP FIRST`: that program must be on this PC before the server can work (for example `uvx` comes with uv, `npx` with Node.js). Look up the official download page, and let the user run the installer. Some apps, such as Blender, also need the server's add-on inside the app: check the server's own instructions.
- **plugin**: `claude plugin marketplace add <source shown>`, then `claude plugin install <name>`.
- **mcp (user)**: `claude mcp add --scope user <name> -- <command>`, or `claude mcp add --scope user --transport http <name> <url>`.
- **mcp (only in a folder)**: the same with `--scope local`, run from that folder.
- **mcp (desktop)**: add it to `mcpServers` in `claude_desktop_config.json`, next to the `claude-code-sessions` folder. Keep what is already in the file.
- **extension**: Claude desktop app > Settings > Extensions. The user installs it there. One that came from a `.mcpb` file needs that file again.
- `<fill in>` and `user fills in`: keys and passwords were left out on purpose. Put a placeholder in the config, tell the user which file and line, and let them type the value there. Don't ask for keys in the chat, since chats are saved as plain text. For servers with a browser login, `/mcp` starts it.

Run `setup` again at the end and report what is still open.

## Free up C:

1. Run `disk`. It can take a few minutes and deletes nothing.
2. Show the `SAFE TO CLEAN` items with sizes and let the user pick (AskUserQuestion with multi-select works well). These are caches and old temp files that get rebuilt. Suggest closing the browser first, since files in use are skipped.
3. `GUESSES` are folders that look left behind by uninstalled programs. The guess can be wrong, and such a folder can hold saved games or work. Ask about each one by name, never as a group, and never suggest "all".
4. Run `clean -Ids "temp;chrome-cache"` with exactly the ids the user chose. Deletion is permanent, so say that before they choose.
5. If C: is still too full, suggest emptying the Recycle Bin, Windows Settings > System > Storage, or moving large videos to another drive. Don't delete anything outside this script's list yourself.
