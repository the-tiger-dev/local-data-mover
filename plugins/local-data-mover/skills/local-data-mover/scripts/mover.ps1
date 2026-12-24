<#
local-data-mover: move local Claude Code data (chats, sidebar, project folders) between Windows PCs.
Runs on Windows PowerShell 5.1. Nothing is uploaded. Import only adds files: it never overwrites or deletes.

  mover.ps1 scan   [-Include "path;path"] [-Skip "path;path"] [-IncludeDeps]   preview an export
  mover.ps1 export [same options] [-Out "folder"]                             make the zip
  mover.ps1 plan   [-Zip "file"] [-Drive D]                                   preview an import
  mover.ps1 import [-Zip "file"] [-Drive D]                                   run it
  mover.ps1 verify                                                            check the last import
  mover.ps1 setup                                                             old PC's skills, plugins, MCP servers, extensions: here or missing
  mover.ps1 disk                                                              free space + what could be cleaned
  mover.ps1 clean  -Ids "temp;chrome-cache"                                   delete ONLY these items from 'disk'
#>
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [ValidateSet('scan', 'export', 'plan', 'import', 'verify', 'setup', 'disk', 'clean')][string]$Command,
  [string]$Include = '', [string]$Skip = '', [switch]$IncludeDeps, [string]$Out = '',
  [string]$Zip = '', [string]$Drive = '', [string]$Ids = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2
try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }
if ($PSVersionTable.PSVersion.Major -lt 6) { Remove-TypeData System.Array -ErrorAction SilentlyContinue }   # 5.1 can write arrays as {value,Count} in JSON
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

# ---------- file system access ----------
# Every path in this script is a Windows path string; Fs() turns it into what .NET should open.
# LDM_TEST_ROOT maps "E:\x" to "<root>/E/x" so the tests can play two PCs with any drives.
$TestRoot = $env:LDM_TEST_ROOT
$LongPaths = $false
if (-not $TestRoot) {
  try {
    [AppContext]::SetSwitch('Switch.System.IO.UseLegacyPathHandling', $false)
    [AppContext]::SetSwitch('Switch.System.IO.BlockLongPaths', $false)
    $LongPaths = [IO.Directory]::Exists('\\?\' + $env:SystemRoot)
  } catch { }
}
function Fs([string]$p) {
  if ($p.Length -eq 2) { $p += '\' }      # "D:" alone would mean the current folder on D
  if ($TestRoot) {
    $rel = ($p.Substring(0, 1).ToUpper() + $p.Substring(2)) -replace '\\', '/'
    return ($TestRoot.TrimEnd('/', '\') + '/' + $rel)
  }
  if ($LongPaths -and $p -match '^[A-Za-z]:\\') { return '\\?\' + $p }
  return $p
}
function HasDir([string]$p) { [IO.Directory]::Exists((Fs $p)) }
function HasFile([string]$p) { [IO.File]::Exists((Fs $p)) }
function MakeDir([string]$p) { [void][IO.Directory]::CreateDirectory((Fs $p)) }
function OpenRead([string]$p) { New-Object IO.FileStream (Fs $p), 'Open', 'Read', 'ReadWrite, Delete' }
function ReadText([string]$p) {
  $r = New-Object IO.StreamReader (OpenRead $p), ([Text.Encoding]::UTF8)
  try { $r.ReadToEnd() } finally { $r.Dispose() }
}
function WriteText([string]$p, [string]$t) { [IO.File]::WriteAllText((Fs $p), $t, (New-Object Text.UTF8Encoding $false)) }
function SubDirs([string]$p) {
  if (HasDir $p) { foreach ($d in (New-Object IO.DirectoryInfo (Fs $p)).GetDirectories()) { "$p\$($d.Name)" } }
}
function SubFiles([string]$p, [string]$pattern) {
  if (HasDir $p) { foreach ($f in (New-Object IO.DirectoryInfo (Fs $p)).GetFiles($pattern)) { "$p\$($f.Name)" } }
}
function GB([double]$b) { if ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } else { '{0:N1} MB' -f ($b / 1MB) } }
function SplitList([string]$s) { @($s -split ';' | ForEach-Object { $_.Trim().Trim('"') } | Where-Object { $_ }) }

# A junction or symlink can point anywhere, so it is never followed. OneDrive files are also
# "reparse points" but are real content, so LinkType decides, not the attribute alone.
function IsLink($info) {
  if (-not ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
  try { return [bool](Get-Item -LiteralPath $info.FullName -Force).LinkType } catch { return $true }
}

$DepNames = @('node_modules', '.venv', '__pycache__', '.next', '.turbo', '.pytest_cache')
$Problems = New-Object Collections.Generic.List[string]     # things that did not get copied
function Walk([string]$root, [bool]$skipDeps, [string[]]$skipPaths = @(), [bool]$openTopLinks = $false) {
  $stack = New-Object Collections.Generic.Stack[string]; $stack.Push('')
  while ($stack.Count) {
    $rel = $stack.Pop()
    $dir = $root; if ($rel) { $dir = "$root\$rel" }
    try { $items = (New-Object IO.DirectoryInfo (Fs $dir)).GetFileSystemInfos() }
    catch { $Problems.Add("cannot open folder: $dir"); continue }
    if ($items.Count -eq 0 -and $rel) { [pscustomobject]@{ Rel = $rel; Size = 0; Time = $null; IsDir = $true } }
    foreach ($i in $items) {
      $r = $i.Name; if ($rel) { $r = "$rel\$($i.Name)" }
      # skill installers put links in ~/.claude/skills, so those are opened, one level only
      if (-not ($openTopLinks -and -not $rel -and $i -is [IO.DirectoryInfo]) -and (IsLink $i)) { $Problems.Add("link not followed: $root\$r"); continue }
      if ($i -is [IO.DirectoryInfo]) {
        if ($skipDeps -and ($DepNames -contains $i.Name -or [IO.File]::Exists((Fs "$root\$r\pyvenv.cfg")))) {
          $script:DepsSkipped++; continue
        }
        if ($skipPaths -contains "$root\$r") { continue }
        $stack.Push($r)
      } else { [pscustomobject]@{ Rel = $r; Size = $i.Length; Time = $i.LastWriteTime; IsDir = $false } }
    }
  }
}
$DepsSkipped = 0
function SumSize($files) { $s = [long]0; foreach ($f in $files) { $s += $f.Size }; $s }

# ---------- this PC ----------
$Home_ = $env:USERPROFILE
$ConfigDir = "$Home_\.claude"; if ($env:CLAUDE_CONFIG_DIR) { $ConfigDir = $env:CLAUDE_CONFIG_DIR.TrimEnd('\') }
$StateDir = "$ConfigDir\local-data-mover"
$SysDrive = $env:SystemDrive.Substring(0, 1).ToUpper()
function Desktop {
  if ($TestRoot) { return "$Home_\Desktop" }
  $d = [Environment]::GetFolderPath('Desktop'); if ($d) { $d } else { "$Home_\Desktop" }
}
function Drives {
  if ($env:LDM_TEST_DRIVES) { return @(ConvertFrom-Json $env:LDM_TEST_DRIVES | ForEach-Object { $_ }) }
  foreach ($d in [IO.DriveInfo]::GetDrives()) {
    if (-not $d.IsReady) { continue }
    [pscustomobject]@{ Letter = $d.Name.Substring(0, 1).ToUpper(); Free = $d.AvailableFreeSpace; Total = $d.TotalSize; Fixed = ($d.DriveType -eq 'Fixed') }
  }
}
function IsRed($d) { $d.Total -gt 0 -and ($d.Free / $d.Total) -lt 0.10 }   # same 10% line where Explorer turns the bar red

# The desktop app keeps its sidebar in claude-code-sessions; the parent folder depends on how the app was installed.
function DesktopRoots {
  $c = @("$env:APPDATA\Claude")
  $c += @(SubDirs "$env:LOCALAPPDATA\Claude-Data")
  $c += @(SubDirs "$env:LOCALAPPDATA\Packages" | Where-Object { $_ -match '\\Claude_[^\\]*$' } | ForEach-Object { "$_\LocalCache\Roaming\Claude" })
  $found = foreach ($p in $c) {
    if (HasDir "$p\claude-code-sessions") {
      $newest = [datetime]::MinValue
      foreach ($f in (Walk "$p\claude-code-sessions" $false)) { if ($f.Time -and $f.Time -gt $newest) { $newest = $f.Time } }
      [pscustomobject]@{ Path = $p; Newest = $newest }
    }
  }
  @($found | Sort-Object Newest -Descending | ForEach-Object { $_.Path })
}

# ---------- paths inside Claude's files ----------
function EncodeDir([string]$p) { $p -replace '[^a-zA-Z0-9]', '-' }      # how Claude names ~/.claude/projects/<folder>
function JsonStr([string]$s) { (ConvertFrom-Json ('{"v":"' + $s + '"}')).v }
$CwdRx = [regex]'"(?:cwd|originCwd)"\s*:\s*"((?:[^"\\]|\\.)+)"'
function CleanPath([string]$p) {
  $p = $p -replace '/', '\'
  if ($p -notmatch '^[A-Za-z]:\\') { return $null }
  $p = $p.Substring(0, 1).ToUpper() + $p.Substring(1).TrimEnd('\')
  if ($p.Length -eq 2) { $p += '\' }
  $p
}
function IsUnder([string]$p, [string]$root) {
  $root = $root.TrimEnd('\')
  $p -eq $root -or $p.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)
}
# The folder a transcript directory belongs to: the recorded cwd that encodes to the directory's own name.
function TranscriptCwd([string]$dir) {
  $first = $null; $name = $dir.Substring($dir.LastIndexOf('\') + 1)
  foreach ($f in (SubFiles $dir '*.jsonl')) {
    $r = New-Object IO.StreamReader (OpenRead $f), ([Text.Encoding]::UTF8)
    try {
      for ($n = 0; $n -lt 60 -and ($line = $r.ReadLine()) -ne $null; $n++) {
        foreach ($m in $CwdRx.Matches($line)) {
          $c = JsonStr $m.Groups[1].Value
          if ((EncodeDir $c) -eq $name) { return $c }
          if (-not $first) { $first = $c }
        }
      }
    } finally { $r.Dispose() }
  }
  $first
}

# ========================= EXPORT =========================
$ClaudeItems = @('projects', 'file-history', 'tasks', 'todos', 'plans', 'paste-cache', 'uploads', 'agent-memory', 'skills', 'agents',
  'commands', 'rules', 'output-styles', 'themes', 'workflows', 'history.jsonl', 'CLAUDE.md', 'settings.json', 'keybindings.json')

function Collect {
  $cwds = New-Object Collections.Generic.List[string]
  $dirs = @{}
  foreach ($d in (SubDirs "$ConfigDir\projects")) {
    $c = TranscriptCwd $d
    if ($c) { $dirs[$d.Substring($d.LastIndexOf('\') + 1)] = $c; $cwds.Add($c) }
  }
  $roots = @(DesktopRoots)
  # Several roots can hold the same card (app reinstalled another way): the newest root wins.
  $cards = @{}
  foreach ($r in $roots) {
    foreach ($kind in 'claude-code-sessions', 'local-agent-mode-sessions') {
      if (-not (HasDir "$r\$kind")) { continue }
      foreach ($f in (Walk "$r\$kind" $false)) {
        $key = "$kind\$($f.Rel)"
        if ($f.IsDir -or $cards.ContainsKey($key)) { continue }
        $cards[$key] = [pscustomobject]@{ Full = "$r\$key"; Size = $f.Size; Time = $f.Time }
        if ($kind -eq 'claude-code-sessions' -and $key -match '\\local_[^\\]*\.json$') {
          foreach ($m in $CwdRx.Matches((ReadText "$r\$key"))) { $cwds.Add((JsonStr $m.Groups[1].Value)) }
        }
      }
    }
  }
  $inc = @(SplitList $Include | ForEach-Object { CleanPath $_ }); $skp = @(SplitList $Skip | ForEach-Object { CleanPath $_ })
  $ask = @("$Home_\Desktop", "$Home_\Documents", "$Home_\Downloads", "$Home_\OneDrive", (Desktop))
  $never = @($Home_, $Home_.Substring(0, $Home_.LastIndexOf('\')))
  $list = @{}; $odd = @{}
  foreach ($i in $inc) { if ($i) { $cwds.Add($i) } }
  foreach ($c in $cwds) {
    $p = CleanPath $c
    if (-not $p) { $odd[$c] = 1; continue }
    $p = $p -replace '(?i)\\\.claude\\worktrees\\.*$', ''
    if ($list.ContainsKey($p)) { continue }
    $s = 'ok'
    if ($p.Length -le 3 -or $never -contains $p -or $p -match '^[A-Za-z]:\\(Windows|Program Files|Program Files \(x86\)|ProgramData)(\\|$)') { $s = 'too-broad' }
    elseif (-not (HasDir $p)) { $s = 'missing' }
    elseif ($skp -contains $p) { $s = 'skipped' }
    elseif (($ask -contains $p -or (IsUnder $p "$Home_\AppData") -or (IsUnder $p $ConfigDir)) -and $inc -notcontains $p) { $s = 'ask' }
    $list[$p] = $s
  }
  # A project inside another exported project is already covered by it.
  $ok = @($list.Keys | Where-Object { $list[$_] -eq 'ok' })
  foreach ($p in $ok) { foreach ($q in $ok) { if ($p -ne $q -and (IsUnder $p $q)) { $list[$p] = 'inside-other' } } }
  $id = 0
  $projects = foreach ($p in ($list.Keys | Sort-Object)) {
    $files = @(); $before = $DepsSkipped
    if ($list[$p] -eq 'ok') { $id++; $files = @(Walk $p (-not $IncludeDeps) $skp) }
    [pscustomobject]@{ Id = $id; Path = $p; Status = $list[$p]; Files = $files; Bytes = (SumSize $files); Deps = $script:DepsSkipped - $before }
  }
  $claude = foreach ($i in $ClaudeItems) {
    if (HasFile "$ConfigDir\$i") {
      $fi = New-Object IO.FileInfo (Fs "$ConfigDir\$i"); [pscustomobject]@{ Rel = $i; Size = $fi.Length; Time = $fi.LastWriteTime; IsDir = $false }
    } elseif (HasDir "$ConfigDir\$i") {
      # 'synced' skills come back with the account login; .trash is trash
      foreach ($f in (Walk "$ConfigDir\$i" $false @("$ConfigDir\skills\synced", "$ConfigDir\skills\.trash") ($i -eq 'skills'))) { if (-not $f.IsDir) { $f.Rel = "$i\$($f.Rel)"; $f } }
    }
  }
  [pscustomobject]@{ Projects = @($projects); Claude = @($claude); Cards = $cards; Dirs = $dirs; Odd = @($odd.Keys); Roots = $roots; Setup = @(SetupItems) }
}

# ========================= SETUP (skills, plugins, MCP servers, extensions) =========================
# .claude.json often lists one folder twice ("C:/x" and "c:/x"), which plain ConvertFrom-Json refuses.
function JsonDict([string]$file) {
  if (-not (HasFile $file)) { return @{} }
  try {
    $t = ReadText $file
    if ($PSVersionTable.PSVersion.Major -ge 6) { return (ConvertFrom-Json $t -AsHashtable) }
    Add-Type -AssemblyName System.Web.Extensions
    $j = New-Object Web.Script.Serialization.JavaScriptSerializer; $j.MaxJsonLength = [int]::MaxValue; $j.RecursionLimit = 200
    return $j.DeserializeObject($t)
  } catch { $Problems.Add("cannot read: $file"); return @{} }
}
function Val($d, [string]$k) { if ($d -is [Collections.IDictionary] -and $d.ContainsKey($k)) { return $d[$k] } }
function KeysOf($d) { if ($d -is [Collections.IDictionary]) { @($d.Keys) } }

# Only the shape of a command goes in the zip. Anything that could be a key becomes <fill in>.
$KeyWord = '(key|token|secret|pass|passwd|password|auth|cred|credential|credentials|bearer|pat|pwd)'
$LongId = [Text.RegularExpressions.MatchEvaluator] { param($x) if ($x.Value -match '\d' -or ($x.Value -cmatch '[a-z]' -and $x.Value -cmatch '[A-Z]' -and $x.Value -notmatch '[-_]')) { '<fill in>' } else { $x.Value } }
function Redact([string]$a) {
  if ($a -match '^[A-Za-z]:[\\/]') { return $a }
  if ($a -match '^([\w-]+):\s') { return "$($Matches[1]): <fill in>" }
  if ($a -match "(?i)^(-{0,2}[\w-]*$KeyWord[\w-]*=)") { return "$($Matches[1])<fill in>" }
  $a = $a -replace '(://)[^/@\s]+@', '$1<fill in>@' -replace '(://[^?\s]*)\?.*$', '$1?<fill in>'
  [regex]::Replace($a, '[A-Za-z0-9_\-]{20,}', $LongId)
}
function Programs {
  if ($TestRoot) { return @($env:LDM_TEST_PROGRAMS -split ';' | Where-Object { $_ }) }
  if (-not $script:ProgramList) {
    $n = @()
    foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*') {
      foreach ($i in @(Get-ItemProperty $k -ErrorAction SilentlyContinue)) { if ($i.PSObject.Properties['DisplayName']) { $n += [string]$i.DisplayName } }
    }
    try { $n += @(Get-AppxPackage | ForEach-Object { $_.Name }) } catch { }
    $script:ProgramList = @($n | Where-Object { $_ } | Sort-Object -Unique)
  }
  $script:ProgramList
}
$ProgramList = $null
# "blender-mcp" on a PC that has "Blender 4.2" means the server needs that app.
function AppWord([string]$name) {
  $stop = 'server|local|claude|desktop|google|microsoft|windows|context|tools|tool|code|file|files|filesystem|memory|fetch|browser|client|connector|extension|remote|project|anthropic|python|node|control|official|data|search'
  foreach ($w in ($name.ToLower() -split '[^a-z0-9]+' | Where-Object { $_.Length -ge 4 -and $_ -notmatch "^($stop)$" })) { if (@(Programs | Where-Object { $_ -match "(?i)(^|[^a-z])$w" }).Count) { return $w } }
  ''
}
function HasExe([string]$exe) {
  if ($exe -match '^[A-Za-z]:[\\/]') { return (HasFile ($exe -replace '/', '\')) }
  if ($TestRoot) { return (Programs) -contains $exe }
  [bool](Get-Command $exe -ErrorAction SilentlyContinue)
}
function McpItem([string]$name, $cfg, [string]$where, [string]$folder) {
  $cmd = [string](Val $cfg 'command'); $url = [string](Val $cfg 'url'); $need = ''; $uses = @()
  $fill = @(KeysOf (Val $cfg 'env')) + @(KeysOf (Val $cfg 'headers'))
  if ($cmd) {
    $argv = @(Val $cfg 'args' | Where-Object { $_ -ne $null } | ForEach-Object { [string]$_ }); $show = @(); $hide = $false
    foreach ($a in $argv) {
      if ($hide) { $show += '<fill in>'; $hide = $false; continue }
      if ($a -match "(?i)^(-H|--?([\w-]*-)?(header|$KeyWord))$") { $hide = $true }
      $show += Redact $a
      if ($a -match '^[A-Za-z]:[\\/]') { $p = CleanPath $a; if (HasFile $p) { $p = $p.Substring(0, $p.LastIndexOf('\')) }; $uses += $p }
    }
    $need = $cmd; if ($cmd -match '(?i)^cmd(\.exe)?$' -and $argv.Count -gt 1) { $need = $argv[1] }
    $detail = (@($cmd) + $show) -join ' '
  } else { $detail = "$(Val $cfg 'type') $(Redact $url)".Trim() }
  [ordered]@{ kind = 'mcp'; name = $name; where = $where; folder = $folder; detail = $detail; fill = @($fill | Where-Object { $_ }); need = $need; uses = $uses; app = (AppWord "$name $detail") }
}
function SetupItems {
  foreach ($d in (SubDirs "$ConfigDir\skills")) { $n = $d.Substring($d.LastIndexOf('\') + 1); if ($n -notin 'synced', '.trash') { [ordered]@{ kind = 'skill'; name = $n } } }
  $markets = JsonDict "$ConfigDir\plugins\known_marketplaces.json"
  foreach ($id in (KeysOf (Val (JsonDict "$ConfigDir\plugins\installed_plugins.json") 'plugins'))) {
    if ($id -match '@(synced|inline|skills-dir)$') { continue }     # synced ones come back with the login
    $src = Val (Val $markets $id.Substring($id.LastIndexOf('@') + 1)) 'source'; $from = ''
    foreach ($k in 'repo', 'url', 'path') { if (-not $from) { $from = [string](Val $src $k) } }
    [ordered]@{ kind = 'plugin'; name = $id; detail = (Redact $from) }
  }
  $cj = "$Home_\.claude.json"; if ($env:CLAUDE_CONFIG_DIR) { $cj = "$ConfigDir\.claude.json" }
  $all = JsonDict $cj; $m = Val $all 'mcpServers'
  foreach ($n in (KeysOf $m)) { McpItem $n (Val $m $n) 'user' '' }
  $projects = Val $all 'projects'; $seen = @{}
  foreach ($p in (KeysOf $projects)) {
    $m = Val (Val $projects $p) 'mcpServers'; $folder = CleanPath $p
    foreach ($n in (KeysOf $m)) { if ($folder -and -not $seen.ContainsKey("$folder|$n")) { $seen["$folder|$n"] = 1; McpItem $n (Val $m $n) 'project' $folder } }
  }
  $seen = @{}
  foreach ($r in (DesktopRoots)) {
    $m = Val (JsonDict "$r\claude_desktop_config.json") 'mcpServers'
    foreach ($n in (KeysOf $m)) { if (-not $seen.ContainsKey($n)) { $seen[$n] = 1; McpItem $n (Val $m $n) 'desktop' '' } }
    foreach ($d in (SubDirs "$r\Claude Extensions")) {
      $j = JsonDict "$d\manifest.json"; $n = [string](Val $j 'display_name'); if (-not $n) { $n = [string](Val $j 'name') }
      if ($n -and -not $seen.ContainsKey("ext $n")) { $seen["ext $n"] = 1; [ordered]@{ kind = 'extension'; name = $n; detail = "version $(Val $j 'version')"; app = (AppWord "$n $(Val $j 'name')") } }
    }
  }
}
function ShowSetup($old, $pairs) {
  $have = @{}
  foreach ($i in @(SetupItems)) {
    $have["$($i.kind)|$($i.name)|$(if ($i.kind -eq 'mcp') { $i.where + $i.folder })"] = 1
  }
  $ready = @(); $add = @()
  foreach ($i in $old) {
    $f = ''; $where = ''
    if ($i.kind -eq 'mcp') { if ($i.folder) { $f = MapPath $i.folder $pairs }; $where = $i.where + $f }
    $label = "$($i.kind) $($i.name)"; if ($f) { $label += " (only in $f)" } elseif ($i.kind -eq 'mcp') { $label += " ($($i.where))" }
    if ($have.ContainsKey("$($i.kind)|$($i.name)|$where")) { $ready += $label; continue }
    if ($i.kind -eq 'skill') { $add += "$label : copied by the import"; continue }
    $t = "$label : $($i.detail)"
    if ($i.kind -eq 'mcp') {
      foreach ($q in $pairs) { $t = $t -replace ('(?i)(?<![\w])' + [regex]::Escape($q.Old.TrimEnd('\')) + '(?=[\\/ ]|$)'), $q.New.TrimEnd('\').Replace('$', '$$') }
      if ($i.fill.Count) { $t += " | user fills in: $($i.fill -join ', ')" }
      if ($i.need) { $exe = MapPath $i.need $pairs; if (-not (HasExe $exe)) { $t += " | INSTALL FIRST: $exe" } }
      foreach ($u in $i.uses) { $u2 = MapPath $u $pairs; if (-not (HasDir $u2)) { $t += " | FOLDER MISSING: $u2" } }
    }
    if ($i.kind -ne 'plugin' -and $i.app) {
      $hit = @(Programs | Where-Object { $_ -match "(?i)(^|[^a-z])$($i.app)" })
      if ($hit.Count) { $t += " | works with app: $($hit[0]) (installed)" } else { $t += " | INSTALL APP FIRST: $($i.app)" }
    }
    $add += $t
  }
  "SETUP ALREADY HERE ($($ready.Count)): $($ready -join ', ')"
  "SETUP TO ADD ($($add.Count)):"; foreach ($a in $add) { "  $a" }
}
function DoSetup {
  $s = @(SubFiles $StateDir '*.json' | ForEach-Object { ConvertFrom-Json (ReadText $_) } | Sort-Object when -Descending)
  if ($s.Count -and -not $Zip) { ShowSetup $s[0].setup $s[0].pairs; return }
  $z = OpenZip (FindZip); try { $m = ReadManifest $z; ShowSetup $m.setup (MakePlan $z $m).Pairs } finally { $z.Dispose() }
}
function Setting([string]$name) {
  try { $j = ConvertFrom-Json (ReadText "$ConfigDir\settings.json"); if ($j.PSObject.Properties[$name]) { return $j.$name } } catch { }
}

function ShowScan($d) {
  $chats = @($d.Claude | Where-Object { $_.Rel -match '^projects\\[^\\]+\\[^\\]+\.jsonl$' }).Count
  $cards = @($d.Cards.Keys | Where-Object { $_ -match '^claude-code-sessions\\.*\\local_[^\\]*\.json$' }).Count
  "CHATS: $chats transcripts, $cards sidebar entries"
  if (-not $d.Roots.Count) { 'WARNING: desktop app data not found, so there is no sidebar list to export (terminal-only chats are still included)' }
  'PROJECT FOLDERS:'
  $say = @{ 'ok' = 'EXPORT'; 'missing' = 'CHATS ONLY (folder no longer exists)'; 'too-broad' = 'CHATS ONLY (whole home folder, drive or system folder)'
    'skipped' = 'CHATS ONLY (skipped by you)'; 'ask' = 'ASK USER (general folder: add with -Include)'; 'inside-other' = 'EXPORT (inside a folder above)' }
  foreach ($p in $d.Projects) {
    $x = ''; if ($p.Status -eq 'ok') { $x = "  $($p.Files.Count) files, $(GB $p.Bytes)" }
    if ($p.Deps) { $x += "  [$($p.Deps) rebuildable folders left out, e.g. node_modules]" }
    "  $($p.Path)  ->  $($say[$p.Status])$x"
  }
  foreach ($o in $d.Odd) { "  $o  ->  NOT SUPPORTED (WSL, network or SSH path): chats only" }
  "SETUP: $($d.Setup.Count) skills, plugins, MCP servers and extensions"
  foreach ($i in $d.Setup) {
    $x = ''; if ($i.kind -ne 'skill') { $x = " : $($i.detail)" }; "  $($i.kind) $($i.name)$x"
    if ($i.kind -eq 'mcp') { foreach ($u in $i.uses) {
      if ($u -notmatch '^[A-Za-z]:\\(Windows|Program Files|Program Files \(x86\))(\\|$)|\\AppData\\' -and (HasDir $u) -and -not @($d.Projects | Where-Object { $_.Status -eq 'ok' -and (IsUnder $u $_.Path) }).Count) { "    NOTE: runs from or uses $u, which is not in the export (add with -Include)" }
    } }
  }
  $total = (SumSize $d.Claude) + (SumSize $d.Cards.Values) + (SumSize $d.Projects.ForEach({ [pscustomobject]@{ Size = $_.Bytes } }))
  "TOTAL BEFORE COMPRESSION: $(GB $total)"
}
function ShowProblems {
  if ($Problems.Count) {
    "NOT COPIED ($($Problems.Count)):"
    $Problems | Select-Object -First 25 | ForEach-Object { "  $_" }
    if ($Problems.Count -gt 25) { "  ... and $($Problems.Count - 25) more" }
  }
}

function AddEntry($zip, [string]$name, [string]$full, $time) {
  try { $in = OpenRead $full } catch { $Problems.Add("in use or unreadable: $full"); return }
  try {
    $e = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Fastest)
    if ($time -and $time.Year -ge 1980 -and $time.Year -lt 2100) { $e.LastWriteTime = [DateTimeOffset]$time }
    $o = $e.Open()
    try { $in.CopyTo($o, 1MB) } finally { $o.Dispose() }
    $script:Count++; $script:Bytes += $in.Position
  } finally { $in.Dispose() }
  if ($Clock.ElapsedMilliseconds -gt 5000) { "  ... $Count files, $(GB $Bytes)"; $Clock.Restart() }
}

function DoExport {
  $d = Collect; ShowScan $d
  if (-not $d.Claude.Count -and -not $d.Cards.Count) { throw 'No local Claude Code data found on this PC.' }
  $need = [long]1MB + (SumSize $d.Claude) + (SumSize $d.Cards.Values); foreach ($p in $d.Projects) { $need += $p.Bytes }
  $drives = @(Drives)
  $dir = $Out.TrimEnd('\'); if (-not $dir) { $dir = Desktop }
  if ($dir.Length -eq 2) { $dir += '\' }
  $home1 = @($drives | Where-Object { $_.Letter -eq $dir.Substring(0, 1) })
  if (-not $home1.Count -or $home1[0].Free - $need -lt 1GB) {
    $alt = @($drives | Where-Object { $_.Free - $need -gt 1GB } | Sort-Object Free -Descending)
    if ($Out -or -not $alt.Count) { throw "Not enough free space for the zip: needs up to $(GB $need). Free some space, or connect a drive and pass -Out." }
    $dir = "$($alt[0].Letter):\"; "NOTE: the Desktop drive is too full, so the zip goes to $dir"
  }
  $file = "$($dir.TrimEnd('\'))\claude-local-data_$(Get-Date -Format 'yyyy-MM-dd_HHmmss').zip"
  $part = "$file.partial"
  $script:Count = 0; $script:Bytes = [long]0; $script:Clock = [Diagnostics.Stopwatch]::StartNew()
  MakeDir $dir
  $fs = New-Object IO.FileStream (Fs $part), 'Create'
  try {
    $z = New-Object IO.Compression.ZipArchive $fs, 'Create'
    try {
      foreach ($f in $d.Claude) { AddEntry $z ("claude/$($f.Rel)" -replace '\\', '/') "$ConfigDir\$($f.Rel)" $f.Time }
      foreach ($k in $d.Cards.Keys) { AddEntry $z ("desktop/$k" -replace '\\', '/') $d.Cards[$k].Full $d.Cards[$k].Time }
      foreach ($p in $d.Projects) {
        foreach ($f in $p.Files) {
          $n = "projects/$($p.Id)/$($f.Rel)" -replace '\\', '/'
          if ($f.IsDir) { [void]$z.CreateEntry("$n/") } else { AddEntry $z $n "$($p.Path)\$($f.Rel)" $f.Time }
        }
      }
      $m = [ordered]@{
        format = 'local-data-mover'; version = 1; id = [guid]::NewGuid().ToString(); created = (Get-Date).ToString('s')
        home = $Home_; files = $Count; bytes = $Bytes; transcriptDirs = $d.Dirs
        projects = @($d.Projects | Where-Object { $_.Status -eq 'ok' } | ForEach-Object { [ordered]@{ id = $_.Id; path = $_.Path; files = $_.Files.Count; bytes = $_.Bytes } })
        cleanupPeriodDays = [int](Setting 'cleanupPeriodDays');   # 5.1 writes an empty result as {}
        setup = $d.Setup; notCopied = $Problems.Count
      }
      $w = New-Object IO.StreamWriter ($z.CreateEntry('manifest.json').Open()), (New-Object Text.UTF8Encoding $false)
      $w.Write((ConvertTo-Json $m -Depth 6)); $w.Dispose()
    } finally { $z.Dispose() }
  } catch { $fs.Dispose(); [IO.File]::Delete((Fs $part)); throw }
  # Reopen before calling it done: a zip with the wrong contents must never look finished.
  $z = OpenZip $part
  try { $check = ReadManifest $z } finally { $z.Dispose() }
  [IO.File]::Move((Fs $part), (Fs $file))
  ShowProblems
  "EXPORT DONE: $file"
  "SIZE: $(GB (New-Object IO.FileInfo (Fs $file)).Length)   FILES: $($check.files)"
  if ($file -match '\\OneDrive') { 'WARNING: this Desktop is synced to OneDrive, so the zip will upload there. Move it to a USB drive if you do not want that.' }
  'PRIVATE: the zip is not encrypted and holds your chats and project files (including .env files). Do not share it.'
}

# ========================= IMPORT =========================
function OpenZip([string]$p) {
  try { New-Object IO.Compression.ZipArchive (OpenRead $p), 'Read' }
  catch { throw "The zip cannot be opened (incomplete copy or damaged): $p. Copy it again from the old PC." }
}
function ReadManifest($z) {
  $e = $z.GetEntry('manifest.json'); if (-not $e) { throw 'This zip was not made by local-data-mover (no manifest.json).' }
  $r = New-Object IO.StreamReader ($e.Open()), ([Text.Encoding]::UTF8)
  try { $m = ConvertFrom-Json $r.ReadToEnd() } finally { $r.Dispose() }
  if ($m.format -ne 'local-data-mover' -or $m.version -ne 1) { throw 'This export needs a different version of local-data-mover.' }
  $n = 0; $b = [long]0
  foreach ($x in $z.Entries) {
    if ($x.FullName -match '(^|/)\.\.(/|$)|[\\:]|^/' -or $x.FullName -notmatch '^(manifest\.json$|claude/|desktop/(claude-code-sessions|local-agent-mode-sessions)/|projects/\d+/)') { throw "Unsafe path in zip, import refused: $($x.FullName)" }
    if (-not $x.FullName.EndsWith('/') -and $x.FullName -ne 'manifest.json') { $n++; $b += $x.Length }
  }
  if ($n -ne $m.files -or $b -ne $m.bytes) { throw "The zip is incomplete: expected $($m.files) files, found $n." }
  $m
}
function FindZip {
  if ($Zip) { if (-not (HasFile $Zip)) { throw "File not found: $Zip" }; return $Zip }
  $places = @((Desktop), "$Home_\Desktop", "$Home_\Downloads") + @(Drives | ForEach-Object { "$($_.Letter):" })
  $hit = @($places | Select-Object -Unique | ForEach-Object { SubFiles $_ 'claude-local-data_*.zip' } | Sort-Object { $_.Substring($_.LastIndexOf('\')) } -Descending)
  if (-not $hit.Count) { throw 'No export found on the Desktop, in Downloads or on any drive. Pass its location with -Zip.' }
  $hit[0]
}
function IsEmptyOrMissing([string]$p) { -not (HasDir $p) -or -not (New-Object IO.DirectoryInfo (Fs $p)).GetFileSystemInfos().Count }
function MapPath([string]$p, $pairs) {
  foreach ($q in $pairs) { if (IsUnder $p $q.Old) { return $q.New.TrimEnd('\') + $p.Substring($q.Old.TrimEnd('\').Length) } }
  $p
}

function MakePlan($z, $m) {
  $block = @(); $warn = @()
  $drives = @(Drives | Where-Object { $_.Fixed }); $free = @{}; $total = @{}
  foreach ($x in $drives) { $free[$x.Letter] = [long]$x.Free; $total[$x.Letter] = [long]$x.Total }
  $keep = @{}; foreach ($l in $free.Keys) { $keep[$l] = [long]512MB }; $keep[$SysDrive] = [long]2GB
  $prev = $null; if (HasFile "$StateDir\$($m.id).json") { $prev = ConvertFrom-Json (ReadText "$StateDir\$($m.id).json") }

  $data = [long]0; foreach ($e in $z.Entries) { if ($e.FullName -notmatch '^projects/') { $data += $e.Length } }
  if ($prev) { $data = 0 }
  $free[$SysDrive] -= $data
  $want = $Drive.TrimEnd(':', '\').ToUpper()
  if ($want -and -not $free.ContainsKey($want)) { throw "Drive ${want}: is not a fixed drive on this PC." }
  function Base([string]$l) { if ($l -eq $SysDrive) { "$Home_\Claude Projects" } else { "${l}:" } }
  function Roomiest { if ($want) { $want } else { @($free.Keys | Sort-Object { $free[$_] } -Descending)[0] } }

  $taken = @{}; $projects = @()
  foreach ($p in $m.projects) {
    $old = $p.path; $l = $old.Substring(0, 1); $why = ''
    $done = $null; if ($prev) { $done = @($prev.projects | Where-Object { $_.id -eq $p.id })[0] }
    if ($done) { $new = $done.new; $why = 'continuing an earlier import'; $need = [Math]::Max([long]0, [long]$p.bytes - (SumSize @(Walk $new $false))) }
    else {
      $need = [long]$p.bytes; $new = $old
      if (IsUnder $old $m.home) { $new = $Home_ + $old.Substring($m.home.Length); $l = $Home_.Substring(0, 1).ToUpper() }
      if (-not $free.ContainsKey($l)) { $why = "no ${l}: drive on this PC" }
      elseif ($free[$l] - $need -lt $keep[$l]) { $why = "not enough space on ${l}:" }
      if ($why) { $l = Roomiest; $new = "$(Base $l)$($old.Substring(2))" }
      $try = $new; $n = 1
      while ($taken.ContainsKey($try) -or -not (IsEmptyOrMissing $try)) { $try = "$new-from-old-pc"; if ($n -gt 1) { $try += "-$n" }; $n++ }
      if ($try -ne $new) { $why = (@($why, 'a different folder with this name is already here') | Where-Object { $_ }) -join '; '; $new = $try }
    }
    $taken[$new] = 1; $l = $new.Substring(0, 1).ToUpper()
    if ($free.ContainsKey($l)) { $free[$l] -= $need }
    $projects += [pscustomobject]@{ id = $p.id; old = $old; new = $new; bytes = $p.bytes; why = $why }
  }
  foreach ($l in $free.Keys) { if ($free[$l] -lt $keep[$l]) { $block += "${l}: needs about $(GB ($keep[$l] - $free[$l])) more free space (run 'disk')" } }
  $sys = @($drives | Where-Object { $_.Letter -eq $SysDrive })[0]
  if ($sys -and (IsRed $sys)) { $warn += "${SysDrive}: is in the red (under 10% free): clean it first (run 'disk')" }

  # Longest old path first, so a project beats the drive or home folder it sits in.
  $pairs = @($projects | ForEach-Object { [pscustomobject]@{ Old = $_.old; New = $_.new } })
  if ($prev) { $pairs = @($prev.pairs | ForEach-Object { [pscustomobject]@{ Old = $_.Old; New = $_.New } }) }
  else {
    if ($m.home -ne $Home_) { $pairs += [pscustomobject]@{ Old = $m.home; New = $Home_ } }
    $used = @($m.transcriptDirs.PSObject.Properties | ForEach-Object { CleanPath $_.Value } | Where-Object { $_ } | ForEach-Object { $_.Substring(0, 1) } | Sort-Object -Unique)
    foreach ($l in $used) { if (-not $free.ContainsKey($l)) { $pairs += [pscustomobject]@{ Old = "${l}:"; New = (Base (Roomiest)) } } }
  }
  $pairs = @($pairs | Where-Object { $_.Old -ne $_.New } | Sort-Object { $_.Old.Length } -Descending)

  $roots = @(DesktopRoots); $cards = @($z.Entries | Where-Object { $_.FullName -match '^desktop/claude-code-sessions/' })
  if ($cards.Count -and -not $roots.Count) { $block += 'The Claude desktop app has no Code data here yet: open the app, sign in, send one message in a Code chat, then run again.' }
  elseif ($cards.Count) {
    $from = @($cards | ForEach-Object { $_.FullName.Split('/')[2] } | Sort-Object -Unique)
    $here = @(SubDirs "$($roots[0])\claude-code-sessions" | ForEach-Object { $_.Substring($_.LastIndexOf('\') + 1) })
    if ($here.Count -and -not @($from | Where-Object { $here -contains $_ }).Count) { $block += 'DIFFERENT ACCOUNT: these chats belong to another Claude login. Sign in to the desktop app with the same account as the old PC, otherwise they stay hidden.' }
  }
  $oldKeep = 30; if ($m.cleanupPeriodDays) { $oldKeep = [int]$m.cleanupPeriodDays }
  $newKeep = Setting 'cleanupPeriodDays'; if (-not $newKeep) { $newKeep = 30 }
  if ($oldKeep -gt $newKeep) { $warn += "CHAT CLEANUP: this PC deletes terminal chats after $newKeep days, the old one after $oldKeep. Set cleanupPeriodDays to $oldKeep in $ConfigDir\settings.json BEFORE importing, or old chats can disappear." }
  [pscustomobject]@{ Projects = $projects; Pairs = $pairs; Root = @($roots + $null)[0]; Block = $block; Warn = $warn; Data = $data }
}
function ShowPlan($m, $plan, $file) {
  "ZIP: $file   (made $($m.created), $($m.files) files, $(GB $m.bytes))"
  'DRIVES:'; foreach ($d in (Drives)) { $r = ''; if (IsRed $d) { $r = '  RED' }; "  $($d.Letter):  $(GB $d.Free) free of $(GB $d.Total)$r" }
  'WHERE THINGS GO:'
  foreach ($p in $plan.Projects) { $w = ''; if ($p.why) { $w = "   ($($p.why))" }; "  $($p.old)  ->  $($p.new)  $(GB $p.bytes)$w" }
  "  chats and settings  ->  $ConfigDir"
  if ($plan.Root) { "  sidebar list  ->  $($plan.Root)" }
  foreach ($w in $plan.Warn) { "WARNING: $w" }
  foreach ($b in $plan.Block) { "BLOCKED: $b" }
  if (-not $plan.Block.Count) { 'READY TO IMPORT' }
}

# Replaces old folder paths in JSON text. Only where a string starts with the path, so chat text is left as it was.
function PathRegex($pairs, [string]$before) {
  if (-not $pairs.Count) { return $null }
  $script:PathMap = @{}
  $alts = foreach ($q in $pairs) {
    $o = $q.Old.TrimEnd('\'); $n = $q.New.TrimEnd('\')
    $PathMap[($o -replace '\\', '\\').ToLower()] = $n -replace '\\', '\\'
    $PathMap[($o -replace '\\', '/').ToLower()] = $n -replace '\\', '/'
    [regex]::Escape(($o -replace '\\', '\\')); [regex]::Escape(($o -replace '\\', '/'))
  }
  New-Object regex ('(?i)(?<=' + $before + '")(' + ($alts -join '|') + ')(?=\\\\|/|")')
}
$Swap = [Text.RegularExpressions.MatchEvaluator] { param($x) $PathMap[$x.Value.ToLower()] }

$Made = New-Object Collections.Generic.HashSet[string]
function Extract($e, [string]$dst, $rx) {
  if (HasFile $dst) { $script:Kept++; return }
  $dir = $dst.Substring(0, $dst.LastIndexOf('\'))
  if ($Made.Add($dir)) { MakeDir $dir }
  $tmp = "$dst.ldmpart"      # finished files only ever appear under their real name
  $in = $e.Open(); $o = New-Object IO.FileStream (Fs $tmp), 'Create'
  try {
    if ($rx) {
      $r = New-Object IO.StreamReader $in, ([Text.Encoding]::UTF8)
      $w = New-Object IO.StreamWriter $o, (New-Object Text.UTF8Encoding $false); $w.NewLine = "`n"
      while (($line = $r.ReadLine()) -ne $null) { $w.WriteLine($rx.Replace($line, $Swap)) }
      $w.Flush()
    } else {
      $in.CopyTo($o, 1MB)
      if ($o.Length -ne $e.Length) { throw "Copy came out the wrong size: $dst" }
    }
  } finally { $o.Dispose(); $in.Dispose() }
  if ($e.LastWriteTime.Year -gt 1980) { [IO.File]::SetLastWriteTime((Fs $tmp), $e.LastWriteTime.LocalDateTime) }
  [IO.File]::Move((Fs $tmp), (Fs $dst)); $script:Count++; $script:Bytes += $e.Length
  if ($Clock.ElapsedMilliseconds -gt 5000) { "  ... $Count files, $(GB $Bytes)"; $Clock.Restart() }
}
function MergeHistory($e, $rx) {
  $dst = "$ConfigDir\history.jsonl"; $seen = New-Object Collections.Generic.HashSet[string]
  if (HasFile $dst) { foreach ($l in ((ReadText $dst) -split "`r?`n")) { [void]$seen.Add($l) } }
  $r = New-Object IO.StreamReader ($e.Open()), ([Text.Encoding]::UTF8); $add = New-Object Text.StringBuilder
  try { while (($l = $r.ReadLine()) -ne $null) { if ($rx) { $l = $rx.Replace($l, $Swap) }; if ($seen.Add($l)) { [void]$add.Append($l).Append("`n") } } } finally { $r.Dispose() }
  [IO.File]::AppendAllText((Fs $dst), $add.ToString(), (New-Object Text.UTF8Encoding $false))
}

function DoImport([bool]$run) {
  $file = FindZip; $z = OpenZip $file
  try {
    $m = ReadManifest $z; $plan = MakePlan $z $m; ShowPlan $m $plan $file
    if (-not $run) { ShowSetup $m.setup $plan.Pairs; return }
    if ($plan.Block.Count) { throw 'Import not started: fix the BLOCKED lines above first. Nothing was changed.' }
    $script:Count = 0; $script:Kept = 0; $script:Bytes = [long]0; $script:Clock = [Diagnostics.Stopwatch]::StartNew()
    $state = [ordered]@{ id = $m.id; when = (Get-Date).ToString('s'); finished = $false; root = $plan.Root; projects = $plan.Projects; pairs = $plan.Pairs; cards = @(); setup = $m.setup }
    MakeDir $StateDir; WriteText "$StateDir\$($m.id).json" (ConvertTo-Json $state -Depth 6)

    $by = @{}; foreach ($p in $plan.Projects) { $by["$($p.id)"] = $p.new; MakeDir $p.new }
    $cwdRx = PathRegex $plan.Pairs '"cwd":\s{0,4}'; $anyRx = PathRegex $plan.Pairs ''
    $names = @{}; $known = @{}; foreach ($x in $m.transcriptDirs.PSObject.Properties) { $known[$x.Name] = $x.Value }
    $had = @{}; foreach ($s in (SubDirs "$ConfigDir\skills")) { $had[$s.Substring($s.LastIndexOf('\') + 1)] = 1 }
    $aside = @(); $cards = @()

    'IMPORTING...'
    foreach ($e in $z.Entries) {
      $part = $e.FullName.Split('/')
      if ($part[0] -eq 'projects') {
        $rel = ($part[2..($part.Count - 1)] -join '\').TrimEnd('\')
        if ($e.FullName.EndsWith('/')) { MakeDir "$($by[$part[1]])\$rel" } else { Extract $e "$($by[$part[1]])\$rel" $null }
      } elseif ($part[0] -eq 'claude') {
        $rel = $part[1..($part.Count - 1)] -join '\'
        if ($rel -eq 'history.jsonl') { MergeHistory $e $anyRx }
        elseif ($part.Count -eq 2 -and (HasFile "$ConfigDir\$rel") -and (New-Object IO.FileInfo (Fs "$ConfigDir\$rel")).Length -eq $e.Length) { $script:Kept++ }
        elseif ($rel -eq 'settings.json' -or ($part.Count -eq 2 -and (HasFile "$ConfigDir\$rel"))) {
          # settings.json can run commands (hooks), so it is never switched on silently.
          Extract $e "$StateDir\from-old-pc\$rel" $null; $aside += $rel
        }
        elseif ($part[1] -eq 'skills' -and $had.ContainsKey($part[2])) { $script:Kept++ }
        elseif ($part[1] -eq 'projects') {
          $d = $part[2]
          if (-not $names.ContainsKey($d)) {
            $new = $d
            if ($known.ContainsKey($d)) {
              $c = CleanPath $known[$d]
              if ($c) { $n = MapPath $c $plan.Pairs; if ($n -ne $c) { $new = EncodeDir $n } }
            } else {
              foreach ($q in $plan.Pairs) { $o = EncodeDir $q.Old.TrimEnd('\'); if ($d -eq $o -or $d -match "^$([regex]::Escape($o))[-.]") { $new = (EncodeDir $q.New.TrimEnd('\')) + $d.Substring($o.Length); break } }
            }
            # shortcut: Claude adds its own hash past 200 characters; those chats open with 'claude --resume <id>' only
            if ($new -ne $d -and $new.Length -gt 200) { $new = $new.Substring(0, 200); $Problems.Add("very long folder path, open its chats with claude --resume: $d") }
            $names[$d] = $new
          }
          $rx = $null; if ($rel.EndsWith('.jsonl')) { $rx = $cwdRx }
          Extract $e "$ConfigDir\projects\$($names[$d])\$($part[3..($part.Count - 1)] -join '\')" $rx
        } else { Extract $e "$ConfigDir\$rel" $null }
      }
    }
    # Sidebar entries last: the app marks an entry as broken if its chat file is not there yet.
    foreach ($e in $z.Entries) {
      if ($plan.Root -and $e.FullName -match '^desktop/') {
        $rel = $e.FullName.Substring(8) -replace '/', '\'
        $rx = $null; if ($rel -match '\\local_[^\\]*\.json$') { $rx = $anyRx }
        if ($rel -match '^claude-code-sessions\\.*\\local_[^\\]*\.json$') { $cards += $rel }
        Extract $e "$($plan.Root)\$rel" $rx
      }
    }
    foreach ($p in $plan.Projects) { MakeDir $p.new }
    foreach ($q in $plan.Pairs) { if ($q.Old.Length -eq 2) { MakeDir $q.New } }
    $state.cards = $cards; $state.finished = $true; WriteText "$StateDir\$($m.id).json" (ConvertTo-Json $state -Depth 6)

    ShowProblems
    "IMPORT DONE: $Count files added, $Kept already there and left alone"
    if ($aside.Count) { "NOT SWITCHED ON: $($aside -join ', ') from the old PC saved in $StateDir\from-old-pc" }
    ShowSetup $m.setup $plan.Pairs
    foreach ($p in $plan.Projects) { if ($p.old -ne $p.new -and (HasDir "$($p.new)\.git\worktrees")) { "GIT WORKTREES MOVED: run 'git worktree repair' with each worktree path in $($p.new)" } }
    'NEXT: quit Claude completely (system tray icon > Quit), open it again, then run verify.'
  } finally { $z.Dispose() }
}

function DoVerify {
  $s = @(SubFiles $StateDir '*.json' | ForEach-Object { ConvertFrom-Json (ReadText $_) } | Sort-Object when -Descending)
  if (-not $s.Count) { throw 'No import has been run on this PC.' }
  $s = $s[0]; $good = 0; $bad = @()
  if (-not $s.finished) { 'WARNING: the last import stopped half way. Run import again: it continues where it stopped.' }
  $have = @{}; foreach ($d in (SubDirs "$ConfigDir\projects")) { foreach ($f in (SubFiles $d '*.jsonl')) { $have[$f.Substring($f.LastIndexOf('\') + 1)] = $d.Substring($d.LastIndexOf('\') + 1) } }
  foreach ($c in $s.cards) {
    if (-not (HasFile "$($s.root)\$c")) { $bad += "$c (removed since the import)"; continue }
    $j = ConvertFrom-Json (ReadText "$($s.root)\$c"); $why = @()
    $id = $null; if ($j.PSObject.Properties['cliSessionId']) { $id = $j.cliSessionId }
    if (-not $id -or -not $have.ContainsKey("$id.jsonl")) { $why += 'chat text missing' }
    if ($j.PSObject.Properties['cwd'] -and (CleanPath $j.cwd) -and -not (HasDir (CleanPath $j.cwd))) { $why += "folder missing: $($j.cwd)" }
    $t = $c; if ($j.PSObject.Properties['title']) { $t = $j.title }
    if ($why.Count) { $bad += "$t ($($why -join ', '))" } else { $good++ }
  }
  foreach ($p in $s.projects) { if (-not (HasDir $p.new)) { $bad += "project folder missing: $($p.new)" } }
  "VERIFY: $good of $(@($s.cards).Count) sidebar chats complete, $(@($s.projects).Count) project folders"
  foreach ($b in ($bad | Select-Object -First 25)) { "  PROBLEM: $b" }
  if ($bad.Count) { 'Chats that were already broken or whose folder was already deleted on the old PC show up here too.' }
}

# ========================= DISK =========================
function Dirs([string[]]$patterns) {   # expands one '*' folder level
  foreach ($p in $patterns) {
    if ($p -match '^(.*?)\\\*\\(.*)$') { $tail = $Matches[2]; foreach ($d in (SubDirs $Matches[1])) { if (HasDir "$d\$tail") { "$d\$tail" } } }
    elseif (HasDir $p) { $p }
  }
}
function OldFiles([string]$dir, [int]$days) {
  $cut = (Get-Date).AddDays(-$days)
  foreach ($f in (Walk $dir $false)) {
    if ($f.IsDir -or ($days -and $f.Rel -match '^claude')) { continue }     # Claude's own temp files belong to open chats
    if ($days -and ($f.Time -gt $cut -or [IO.File]::GetCreationTime((Fs "$dir\$($f.Rel)")) -gt $cut)) { continue }
    $f
  }
}
function CleanItems {
  $L = $env:LOCALAPPDATA; $chromium = 'Cache', 'Code Cache', 'GPUCache'
  $defs = @(
    @('temp', 'Temporary files older than 2 days', 2, @("$L\Temp")),
    @('windows-temp', 'Windows temporary files older than 2 days', 2, @("$env:SystemRoot\Temp")),
    @('chrome-cache', 'Chrome cache (not passwords, history or logins)', 0, @($chromium | ForEach-Object { "$L\Google\Chrome\User Data\*\$_" })),
    @('edge-cache', 'Edge cache (not passwords, history or logins)', 0, @($chromium | ForEach-Object { "$L\Microsoft\Edge\User Data\*\$_" })),
    @('brave-cache', 'Brave cache (not passwords, history or logins)', 0, @($chromium | ForEach-Object { "$L\BraveSoftware\Brave-Browser\User Data\*\$_" })),
    @('firefox-cache', 'Firefox cache (not passwords, history or logins)', 0, @("$L\Mozilla\Firefox\Profiles\*\cache2")),
    @('crash-reports', 'Crash dumps and error reports', 0, @("$L\CrashDumps", "$L\Microsoft\Windows\WER\ReportArchive", "$L\Microsoft\Windows\WER\ReportQueue")),
    @('package-cache', 'npm / pip / yarn download cache (downloaded again when needed)', 0, @("$L\npm-cache\_cacache", "$L\pip\cache", "$L\Yarn\Cache")),
    @('shader-cache', 'Graphics shader cache (rebuilt by games)', 0, @("$L\NVIDIA\DXCache", "$L\D3DSCache"))
  )
  foreach ($d in $defs) {
    $dirs = @(Dirs $d[3]); $size = [long]0
    foreach ($x in $dirs) { $size += SumSize @(OldFiles $x $d[2]) }
    if ($size -gt 1MB) { [pscustomobject]@{ Id = $d[0]; Label = $d[1]; Days = $d[2]; Dirs = $dirs; Size = $size; Kind = 'SAFE' } }
  }
}
# Folders left by uninstalled programs. This is a guess from names and dates, so each one needs its own yes.
function Leftovers {
  $names = @()
  if ($TestRoot) { $names = @(Programs) } else {
    $names += @(Programs)
    foreach ($m in "$env:APPDATA\Microsoft\Windows\Start Menu", "$env:ProgramData\Microsoft\Windows\Start Menu") { $names += @(Get-ChildItem -LiteralPath $m -Recurse -Filter *.lnk -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName }) }
    foreach ($d in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs" | Where-Object { $_ })) { $names += @(Get-ChildItem -LiteralPath $d -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) }
    $names += @(Get-Process | ForEach-Object { $_.Name })
    if ($names.Count -lt 20) { return }      # the installed list could not be read, so nothing can be judged
  }
  $all = '|' + (($names | Where-Object { $_ } | ForEach-Object { ($_ -replace '[^a-zA-Z0-9]', '').ToLower() }) -join '|') + '|'
  $protect = '^(microsoft|windows|packages|programs|temp|claude|anthropic|google|mozilla|apple|intel|amd|nvidia|npm|nuget|pip|python|node|java|oracle|git|docker|ssh|connecteddevices|comms|publishers|virtualstore|package cache|ssd|usoshared|regid|softwaredistribution|application data|desktop|documents|start menu|templates|history|elevateddiagnostics|placeholdertile|peerdist|identities|cache|caches|crashdumps|d3dscache|yarn|bravesoftware)'
  $cut = (Get-Date).AddDays(-180)
  foreach ($base in $env:LOCALAPPDATA, $env:APPDATA) {
    foreach ($d in (SubDirs $base)) {
      $n = $d.Substring($d.LastIndexOf('\') + 1); $k = ($n -replace '[^a-zA-Z0-9]', '').ToLower()
      if ($n -match $protect -or $k.Length -lt 4 -or $all.Contains($k)) { continue }
      if (IsLink (New-Object IO.DirectoryInfo (Fs $d))) { continue }
      $files = @(Walk $d $false); $size = SumSize $files
      if ($size -lt 50MB -or @($files | Where-Object { $_.Time -and $_.Time -gt $cut }).Count) { continue }
      [pscustomobject]@{ Id = "leftover:$n"; Label = "maybe left by an uninstalled program, unused for 6+ months: $d"; Dirs = @($d); Size = $size; Days = 0; Kind = 'GUESS' }
    }
  }
}
function DoDisk {
  foreach ($d in (Drives)) { $r = 'ok'; if (IsRed $d) { $r = 'RED (under 10% free)' }; "$($d.Letter):  $(GB $d.Free) free of $(GB $d.Total)  $r" }
  $a = @(CleanItems | Sort-Object Size -Descending); $b = @(Leftovers | Sort-Object Size -Descending); $Problems.Clear()
  "SAFE TO CLEAN on ${SysDrive}: (rebuilt automatically) - total $(GB (SumSize $a))"; foreach ($i in $a) { "  [$($i.Id)]  $(GB $i.Size)  $($i.Label)" }
  'GUESSES, ask about each one by name (may hold saved games, settings or work):'; if (-not $b.Count) { '  none found' }
  foreach ($i in $b) { "  [$($i.Id)]  $(GB $i.Size)  $($i.Label)" }
}
function DoClean {
  $ask = @(SplitList $Ids); if (-not $ask.Count) { throw 'Nothing chosen. Pass -Ids with items from disk.' }
  # Rebuilt from scratch: only folders this script itself lists can ever be deleted.
  $items = @(CleanItems); if (@($ask | Where-Object { $_ -like 'leftover:*' }).Count) { $items += @(Leftovers) }
  $Problems.Clear(); $sum = [long]0
  foreach ($id in $ask) {
    $i = @($items | Where-Object { $_.Id -eq $id }); if (-not $i.Count) { "SKIPPED: '$id' is not in the list"; continue }
    $got = [long]0; $busy = 0
    foreach ($dir in $i[0].Dirs) {
      foreach ($f in @(OldFiles $dir $i[0].Days)) {
        try { $t = Fs "$dir\$($f.Rel)"; [IO.File]::SetAttributes($t, 'Normal'); [IO.File]::Delete($t); $got += $f.Size } catch { $busy++ }
      }
      $subs = @(); $q = New-Object Collections.Generic.Stack[string]; $q.Push($dir)
      while ($q.Count) { $x = $q.Pop(); try { foreach ($s in @(SubDirs $x)) { if (-not (IsLink (New-Object IO.DirectoryInfo (Fs $s))) -and $s -notlike "$env:LOCALAPPDATA\Temp\claude*") { $subs += $s; $q.Push($s) } } } catch { } }
      if ($i[0].Kind -eq 'GUESS') { $subs = @($dir) + $subs }
      # Delete() without 'recursive' only removes folders that are already empty.
      if (-not $i[0].Days) { foreach ($s in ($subs | Sort-Object Length -Descending)) { try { [IO.Directory]::Delete((Fs $s)) } catch { } } }
    }
    $sum += $got; $x = ''; if ($busy) { $x = "  ($busy files in use were left)" }; "CLEANED [$id]: $(GB $got)$x"
  }
  "FREED: $(GB $sum)"
  foreach ($d in (Drives)) { if ($d.Letter -eq $SysDrive) { $r = 'ok'; if (IsRed $d) { $r = 'still RED' }; "$SysDrive`:  $(GB $d.Free) free  $r" } }
}

try {
  switch ($Command) {
    'scan' { ShowScan (Collect); ShowProblems }
    'export' { DoExport }
    'plan' { DoImport $false }
    'import' { DoImport $true }
    'verify' { DoVerify }
    'setup' { DoSetup }
    'disk' { DoDisk }
    'clean' { DoClean }
  }
} catch {
  "ERROR: $($_.Exception.Message)"
  if ($env:LDM_DEBUG) { $_.ScriptStackTrace }
  exit 1
}
