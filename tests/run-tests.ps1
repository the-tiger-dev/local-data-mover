# Plays an old PC (user alice, drives C D E) and several new PCs inside a temp folder. No real data is touched.
$ErrorActionPreference = 'Stop'
$mover = Join-Path $PSScriptRoot '../plugins/local-data-mover/skills/local-data-mover/scripts/mover.ps1'
$exe = (Get-Process -Id $PID).Path
$work = Join-Path ([IO.Path]::GetTempPath()) ("ldm-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:fail = 0; $script:pass = 0
function Ok($cond, $what) { if ($cond) { $script:pass++; "  ok    $what" } else { $script:fail++; "  FAIL  $what" } }
function P($pc, $win) { Join-Path (Join-Path $work $pc) (($win.Substring(0, 1) + $win.Substring(2)) -replace '\\', '/') }
function Put($pc, $win, $text, $daysOld = 0) {
  $f = P $pc $win; [void][IO.Directory]::CreateDirectory((Split-Path $f)); [IO.File]::WriteAllText($f, $text)
  if ($daysOld) { $t = (Get-Date).AddDays(-$daysOld); [IO.File]::SetLastWriteTime($f, $t); try { [IO.File]::SetCreationTime($f, $t); [IO.File]::SetLastWriteTime($f, $t) } catch { } }
}
function Get_($pc, $win) { [IO.File]::ReadAllText((P $pc $win)) }
function Has($pc, $win) { Test-Path -LiteralPath (P $pc $win) }
function Drv($l, $free, $total) { @{ Letter = $l; Free = [long]($free * 1GB); Total = [long]($total * 1GB); Fixed = $true } }
function Run($pc, $user, $drives, [string[]]$a) {
  $env:LDM_TEST_ROOT = Join-Path $work $pc; $env:LDM_TEST_DRIVES = ConvertTo-Json @($drives); $env:LDM_DEBUG = '1'
  $env:USERPROFILE = "C:\Users\$user"; $env:APPDATA = "C:\Users\$user\AppData\Roaming"; $env:LOCALAPPDATA = "C:\Users\$user\AppData\Local"
  $env:SystemDrive = 'C:'; if (-not $env:SystemRoot) { $env:SystemRoot = 'C:\Windows' }
  $ErrorActionPreference = 'Continue'
  $out = & $exe -NoProfile -ExecutionPolicy Bypass -File $mover @a 2>&1 | Out-String
  $script:code = $LASTEXITCODE; $script:last = $out; if ($env:SHOW) { Write-Host "--- $pc $($a -join ' ') [$code]`n$out" }; $out
}
function J($s) { $s -replace '\\', '\\' }
function Chat($pc, $user, $cwd, $id, $text, $daysOld = 0) {
  $d = "C:\Users\$user\.claude\projects\$($cwd -replace '[^a-zA-Z0-9]', '-')"
  Put $pc "$d\$id.jsonl" ("{`"type`":`"summary`"}`n{`"type`":`"user`",`"cwd`":`"$(J $cwd)`",`"message`":`"$text`"}`n{`"cwd`":`"$(J $cwd)\\src`",`"message`":`"see $(J $cwd)\\a.txt and {\`"cwd\`":\`"E:\\\\Work\`"}`"}`n") $daysOld
}
function Card($pc, $user, $cwd, $id, $title, $acct = 'acct1') {
  Put $pc "C:\Users\$user\AppData\Roaming\Claude\claude-code-sessions\$acct\org1\local_$id.json" "{`"sessionId`":`"local_$id`",`"cliSessionId`":`"$id`",`"cwd`":`"$(J $cwd)`",`"originCwd`":`"$(J $cwd)`",`"title`":`"$title`",`"isArchived`":false}"
}
$cards = 'C:\Users\{0}\AppData\Roaming\Claude\claude-code-sessions\acct1\org1'

try {
  # ----- old PC -----
  $hi = [string][char]0x0928 + [char]0x092E + [char]0x0938   # Hindi text, checks UTF-8
  $shop = 'E:\Work\my shop'; $app = 'C:\Users\alice\code\app'; $game = 'D:\game'
  Chat old alice $shop 's1' "$hi shop chat"; Card old alice $shop 's1' "Shop $hi"
  Chat old alice $app 's2' 'app chat'; Card old alice $app 's2' 'App'
  Chat old alice $game 's3' 'game chat'; Card old alice $game 's3' 'Game'
  Chat old alice 'C:\Users\alice' 's4' 'home chat'; Card old alice 'C:\Users\alice' 's4' 'Home'
  Chat old alice 'C:\Users\alice\Desktop' 's5' 'desktop chat'
  Chat old alice 'E:\gone' 's6' 'deleted folder chat'
  Chat old alice "$shop\.claude\worktrees\w1" 's7' 'worktree chat'
  Put old 'C:\Users\alice\.claude\projects\E--Work-my-shop\memory\MEMORY.md' 'remember'
  Put old 'C:\Users\alice\.claude\projects\E--Work-my-shop\s1\subagents\a1.jsonl' "{`"cwd`":`"E:\\Work\\my shop`"}`n"
  Put old 'C:\Users\alice\.claude\history.jsonl' "{`"display`":`"old prompt`",`"project`":`"E:\\Work\\my shop`"}`n"
  Put old 'C:\Users\alice\.claude\settings.json' '{"cleanupPeriodDays":365,"hooks":{}}'
  Put old 'C:\Users\alice\.claude\CLAUDE.md' 'my rules'
  Put old 'C:\Users\alice\.claude\skills\deploy\SKILL.md' 'old skill'
  Put old 'C:\Users\alice\.claude\.credentials.json' 'SECRET-LOGIN'
  # Two spellings of one folder, like the real file has; every SECRET must stay out of the zip.
  Put old 'C:\Users\alice\.claude.json' ('{"oauthAccount":{"x":"SECRET"},"mcpServers":{"blender":{"command":"uvx","args":["blender-mcp"]},' +
    '"github":{"command":"cmd","args":["/c","npx","-y","server-github","--api-key","SECRET1","--token=SECRET2","postgres://u:SECRET3@db/x"],"env":{"GH_TOKEN":"SECRET4"}},' +
    '"zap":{"type":"http","url":"https://mcp.example.com/s/aB3SECRET5aB3SECRET5xyz/mcp?key=SECRET6","headers":{"Authorization":"SECRET7"}},' +
    '"mine":{"command":"python","args":["E:/tools/srv/main.py"]}},' +
    '"projects":{"E:/Work/my shop":{"mcpServers":{"shopdb":{"command":"npx","args":["db"]}}},"e:/Work/my shop":{"mcpServers":{"shopdb":{"command":"npx","args":["db"]}}}}}')
  Put old 'E:\tools\srv\main.py' 'server code'
  Put old 'C:\Users\alice\AppData\Roaming\Claude\claude_desktop_config.json' '{"mcpServers":{"notes":{"command":"npx","args":["notes-mcp"]}}}'
  Put old 'C:\Users\alice\AppData\Roaming\Claude\Claude Extensions\x.blend\manifest.json' '{"name":"blend","display_name":"Blender Tools","version":"1.2"}'
  Put old 'C:\Users\alice\.claude\plugins\installed_plugins.json' '{"version":2,"plugins":{"fmt@tools":[{"scope":"user"}],"acct@synced":[{}]}}'
  Put old 'C:\Users\alice\.claude\plugins\known_marketplaces.json' '{"tools":{"source":{"source":"github","repo":"someone/tools"}}}'
  Put old 'C:\Users\alice\.agents\skills\linked\SKILL.md' 'linked skill'
  [void](New-Item -ItemType $(if ($env:OS -eq 'Windows_NT') { 'Junction' } else { 'SymbolicLink' }) -Path (P old 'C:\Users\alice\.claude\skills\linked') -Target (P old 'C:\Users\alice\.agents\skills\linked'))
  Put old "$shop\index.html" '<h1>shop</h1>'; Put old "$shop\src\$hi.txt" $hi; Put old "$shop\node_modules\x\i.js" 'dep'
  Put old "$shop\.claude\worktrees\w1\f.txt" 'wt'; [void][IO.Directory]::CreateDirectory((P old "$shop\empty"))
  Put old "$app\main.py" 'print(1)'; Put old "$game\g.txt" 'game'; Put old 'C:\Users\alice\Desktop\private.txt' 'private'
  Put old 'C:\Users\alice\taxes.txt' 'taxes'
  $oldDrives = (Drv C 50 200), (Drv D 50 200), (Drv E 50 200)

  'scan and export'
  $env:LDM_TEST_PROGRAMS = 'Blender 4.2;npx;uvx;python'
  $o = Run old alice $oldDrives @('scan')
  Ok ($code -eq 0) 'scan runs'
  Ok ($o -match 'CHATS: 7 transcripts, 4 sidebar') 'counts chats and sidebar entries'
  Ok ($o -match 'Desktop\s+->\s+ASK USER') 'Desktop folder is asked about, not taken'
  Ok ($o -match 'C:\\Users\\alice\s+->\s+CHATS ONLY') 'home folder is never copied whole'
  Ok ($o -match 'E:\\gone\s+->\s+CHATS ONLY') 'deleted project keeps its chats'
  Ok ($o -match 'uses E:\\tools\\srv, which is not in the export') 'local MCP server folder is pointed out'
  $o = Run old alice $oldDrives @('export', '-Include', 'E:\tools\srv')
  Ok ($code -eq 0 -and $o -match 'EXPORT DONE: (C:\\Users\\alice\\Desktop\\(\S+\.zip))') 'export makes a zip on the Desktop'
  $zipName = $Matches[2]; $zip = P old $Matches[1]
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $z = [IO.Compression.ZipFile]::OpenRead($zip); $names = @($z.Entries | ForEach-Object { $_.FullName }); $all = ($z.Entries | ForEach-Object { $r = New-Object IO.StreamReader $_.Open(); $r.ReadToEnd(); $r.Dispose() }) -join "`n"; $z.Dispose()
  Ok ($all -notmatch 'SECRET') 'no login or MCP token in the zip'
  Ok ($all -notmatch 'taxes|private') 'no unrelated personal files in the zip'
  Ok (-not ($names -match 'node_modules')) 'node_modules left out'

  function NewPc($pc, $user, $acct = 'acct1') {
    Card $pc $user "C:\Users\$user" 'n0' 'First chat' $acct; Chat $pc $user "C:\Users\$user" 'n0' 'hello'
    [void][IO.Directory]::CreateDirectory((P $pc "C:\Users\$user\Downloads")); Copy-Item $zip (P $pc "C:\Users\$user\Downloads\$zipName")
  }

  'new PC: other username, no E drive'
  NewPc new1 bob
  Put new1 'C:\Users\bob\.claude\history.jsonl' "{`"display`":`"new prompt`"}`n"
  Put new1 'C:\Users\bob\.claude\skills\deploy\SKILL.md' 'new skill'
  Put new1 'D:\game\other.txt' 'a different project'
  $dr = (Drv C 80 200), (Drv D 150 200)
  Put new1 'C:\Users\bob\.claude.json' '{"mcpServers":{"github":{"command":"npx"}}}'
  $env:LDM_TEST_PROGRAMS = 'npx;python'
  $o = Run new1 bob $dr @('plan')
  Ok ($o -match 'READY TO IMPORT' -and -not (Has new1 'D:\Work')) 'plan finds the zip by itself and changes nothing'
  Ok ($o -match 'no E: drive') 'plan explains the missing drive'
  Ok ($o -match 'CHAT CLEANUP.*365') 'plan warns that old chats could be auto-deleted'
  $o = Run new1 bob $dr @('import')
  Ok ($code -eq 0 -and $o -match 'IMPORT DONE') 'import runs'
  Ok ((Get_ new1 'D:\Work\my shop\index.html') -eq '<h1>shop</h1>') 'E: project goes to the roomiest drive'
  Ok ((Get_ new1 "D:\Work\my shop\src\$hi.txt") -eq $hi) 'Hindi file name and text survive'
  Ok (Has new1 'D:\Work\my shop\empty') 'empty folder kept'
  Ok (Has new1 'C:\Users\bob\code\app\main.py') 'project moves to the new username'
  Ok ((Get_ new1 'D:\game\other.txt') -eq 'a different project' -and -not (Has new1 'D:\game\g.txt') -and (Has new1 'D:\game-from-old-pc\g.txt')) 'existing folder is not mixed or overwritten'
  $t = Get_ new1 'C:\Users\bob\.claude\projects\D--Work-my-shop\s1.jsonl'
  Ok ($t.Contains('"cwd":"D:\\Work\\my shop"') -and $t.Contains('"cwd":"D:\\Work\\my shop\\src"')) 'chat points to the new folder'
  Ok ($t.Contains("$hi shop chat") -and $t.Contains('see E:\\Work\\my shop\\a.txt') -and $t.Contains('{\"cwd\":\"E:\\\\Work\"}')) 'chat text itself is unchanged'
  $bad = 0; foreach ($l in ($t.Trim() -split "`n")) { try { [void](ConvertFrom-Json $l) } catch { $bad++ } }; Ok ($bad -eq 0) 'chat file is still valid'
  Ok ((Has new1 'C:\Users\bob\.claude\projects\D--Work-my-shop\memory\MEMORY.md') -and (Has new1 'C:\Users\bob\.claude\projects\D--Work-my-shop\s1\subagents\a1.jsonl')) 'memory and subagent files move along'
  Ok (Has new1 'C:\Users\bob\.claude\projects\D--Work-my-shop--claude-worktrees-w1\s7.jsonl') 'worktree chat moves along'
  $c = ConvertFrom-Json (Get_ new1 (($cards -f 'bob') + '\local_s1.json'))
  Ok ($c.cwd -eq 'D:\Work\my shop' -and $c.title -eq "Shop $hi") 'sidebar entry points to the new folder'
  Ok ((ConvertFrom-Json (Get_ new1 (($cards -f 'bob') + '\local_s4.json'))).cwd -eq 'C:\Users\bob') 'home-folder chat follows the username'
  Ok (Has new1 (($cards -f 'bob') + '\local_n0.json')) 'chats already on the new PC stay'
  $h = Get_ new1 'C:\Users\bob\.claude\history.jsonl'; Ok ($h -match 'new prompt' -and $h -match 'old prompt') 'prompt history merged'
  Ok ((Get_ new1 'C:\Users\bob\.claude\skills\deploy\SKILL.md') -eq 'new skill') 'existing skill not replaced'
  Ok (-not (Has new1 'C:\Users\bob\.claude\settings.json') -and (Has new1 'C:\Users\bob\.claude\local-data-mover\from-old-pc\settings.json')) 'settings with hooks are not switched on'
  Ok ((Get_ new1 'C:\Users\bob\.claude\skills\linked\SKILL.md') -eq 'linked skill') 'linked skill arrives as a real folder'
  Ok ($o -match 'ALREADY HERE \(\d+\):[^\r\n]*skill linked[^\r\n]*mcp github \(user\)') 'what is already on the new PC is recognised'
  Ok ($o -match 'mcp blender \(user\) : uvx blender-mcp \| INSTALL FIRST: uvx \| INSTALL APP FIRST: blender') 'Blender server says which app and program are missing'
  Ok ($o -match 'mcp mine \(user\) : python D:/?\\?.*srv' -and $o -notmatch 'FOLDER MISSING' -and (Has new1 'D:\tools\srv\main.py')) 'own MCP server moves and its path is updated'
  Ok ($o -match 'shopdb \(only in D:\\Work\\my shop\)' -and ([regex]::Matches($o, 'shopdb')).Count -eq 1) 'project-only server listed once, with the new folder'
  Ok ($o -match 'plugin fmt@tools : someone/tools' -and $o -notmatch 'acct@synced') 'plugin listed with its source; account plugins left to the login'
  Ok ($o -match 'mcp notes \(desktop\)' -and $o -match 'extension Blender Tools') 'desktop servers and extensions listed'
  Ok ($o -match 'user fills in: Authorization') 'needed keys are named, not copied'
  $o = Run new1 bob $dr @('verify'); Ok ($o -match 'VERIFY: 4 of 4') 'verify finds every sidebar chat complete'
  Put new1 'C:\Users\bob\.claude.json' '{"mcpServers":{"github":{"command":"npx"},"blender":{"command":"uvx"}}}'
  $o = Run new1 bob $dr @('setup'); Ok ($o -match 'ALREADY HERE[^\r\n]*mcp blender') 'setup check updates after a server is added'
  $o = Run new1 bob $dr @('import'); Ok ($code -eq 0 -and $o -match 'IMPORT DONE: 0 files added' -and -not (Has new1 'D:\Work\my shop-from-old-pc')) 'running import twice adds nothing twice'
  Ok (@((Get_ new1 'C:\Users\bob\.claude\history.jsonl') -split "`n" | Where-Object { $_ }).Count -eq 2) 'history not doubled'

  'interrupted import'
  Remove-Item -LiteralPath (P new1 'D:\Work\my shop\index.html'); Remove-Item -LiteralPath (P new1 (($cards -f 'bob') + '\local_s1.json'))
  $o = Run new1 bob $dr @('import'); Ok ((Has new1 'D:\Work\my shop\index.html') -and $o -match '2 files added') 'import continues where it stopped'

  'new PC: same username and drives'
  NewPc new2 alice
  $o = Run new2 alice $oldDrives @('import')
  Ok ((Has new2 "$shop\index.html") -and (Get_ new2 'C:\Users\alice\.claude\projects\E--Work-my-shop\s1.jsonl') -eq (Get_ old 'C:\Users\alice\.claude\projects\E--Work-my-shop\s1.jsonl')) 'everything lands in the same place, byte for byte'

  'new PC: only C, then too full'
  NewPc new3 bob
  $o = Run new3 bob @(Drv C 100 200) @('import')
  Ok (Has new3 'C:\Users\bob\Claude Projects\Work\my shop\index.html') 'only C: goes to Claude Projects in the user folder'
  NewPc new4 bob
  $o = Run new4 bob @(Drv C 1 200) @('import')
  Ok ($code -eq 1 -and $o -match 'BLOCKED: C:' -and $o -match 'in the red' -and -not (Has new4 'C:\Users\bob\Claude Projects')) 'full C drive stops the import before any change'

  'wrong account, damaged and hostile zips'
  NewPc new5 bob 'acct2'
  $o = Run new5 bob $dr @('import'); Ok ($code -eq 1 -and $o -match 'DIFFERENT ACCOUNT') 'other Claude account is caught'
  $b = [IO.File]::ReadAllBytes($zip); $cut = New-Object byte[] ([int]($b.Length / 2)); [Array]::Copy($b, $cut, $cut.Length)
  [void][IO.Directory]::CreateDirectory((P new5 'D:\x')); [IO.File]::WriteAllBytes((P new5 'D:\half.zip'), $cut)
  $o = Run new5 bob $dr @('import', '-Zip', 'D:\half.zip'); Ok ($code -eq 1 -and $o -match 'cannot be opened') 'half-copied zip refused'
  Copy-Item $zip (P new5 'D:\evil.zip'); $z = [IO.Compression.ZipFile]::Open((P new5 'D:\evil.zip'), 'Update'); $s = $z.CreateEntry('projects/1/../../evil.txt').Open(); $s.WriteByte(1); $s.Dispose(); $z.Dispose()
  $o = Run new5 bob $dr @('import', '-Zip', 'D:\evil.zip'); Ok ($code -eq 1 -and $o -match 'Unsafe path') 'zip that writes outside its folder refused'

  'disk and clean'
  $L = 'C:\Users\bob\AppData\Local'; $big = 'x' * 3MB
  Put new4 "$L\Temp\old.tmp" $big 10; Put new4 "$L\Temp\today.tmp" $big; Put new4 "$L\Temp\claude\open.txt" $big 10
  Put new4 "$L\Google\Chrome\User Data\Default\Cache\f1" $big; Put new4 "$L\Google\Chrome\User Data\Default\Login Data" 'passwords'
  Put new4 "$L\DeadGame\data.bin" ('x' * 60MB) 400; Put new4 "$L\LiveApp\data.bin" ('x' * 60MB) 400
  $keep = P new4 'C:\Users\bob\precious'; [void][IO.Directory]::CreateDirectory($keep); [IO.File]::WriteAllText("$keep/file.txt", 'x')
  $lnk = P new4 "$L\Google\Chrome\User Data\Default\Cache\link"
  try { [void](New-Item -ItemType $(if ($env:OS -eq 'Windows_NT') { 'Junction' } else { 'SymbolicLink' }) -Path $lnk -Target $keep) } catch { }
  $env:LDM_TEST_PROGRAMS = 'Live App;Google Chrome'
  $o = Run new4 bob @(Drv C 1 200) @('disk')
  Ok ($o -match 'RED' -and $o -match '\[temp\]' -and $o -match '\[chrome-cache\]') 'disk shows red C and what can go'
  Ok ($o -match 'leftover:DeadGame' -and $o -notmatch 'LiveApp') 'leftover guess skips installed programs'
  $o = Run new4 bob @(Drv C 1 200) @('clean', '-Ids', 'temp;chrome-cache;C:\Users\bob\precious')
  Ok (-not (Has new4 "$L\Temp\old.tmp") -and (Has new4 "$L\Temp\today.tmp") -and (Has new4 "$L\Temp\claude\open.txt")) 'only old temp files go, Claude temp stays'
  Ok (-not (Has new4 "$L\Google\Chrome\User Data\Default\Cache\f1") -and (Has new4 "$L\Google\Chrome\User Data\Default\Login Data")) 'browser cache goes, passwords stay'
  Ok ((Test-Path "$keep/file.txt") -and $o -match 'SKIPPED') 'links are not followed and other folders cannot be named'
  Ok (Has new4 "$L\DeadGame\data.bin") 'leftover stays until it is chosen by name'
  $o = Run new4 bob @(Drv C 1 200) @('clean', '-Ids', 'leftover:DeadGame'); Ok (-not (Has new4 "$L\DeadGame") -and (Has new4 "$L\LiveApp\data.bin")) 'chosen leftover goes, nothing else'
} finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
"`n$pass passed, $fail failed"
if ($fail) { exit 1 }
