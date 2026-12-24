# Windows only, meant for CI: the same round trip on the real disk, registry and drive list, with a path over 260 characters.
$ErrorActionPreference = 'Stop'
$mover = Join-Path $PSScriptRoot '..\plugins\local-data-mover\skills\local-data-mover\scripts\mover.ps1'
$root = "$env:SystemDrive\ldm-real-$PID"; $env:LDM_DEBUG = '1'
function L($p) { '\\?\' + $p }
function Put($p, $t) { [void][IO.Directory]::CreateDirectory((L (Split-Path $p))); [IO.File]::WriteAllText((L $p), $t) }
function Be($user) { $env:USERPROFILE = "$root\$user"; $env:APPDATA = "$root\$user\AppData\Roaming"; $env:LOCALAPPDATA = "$root\$user\AppData\Local"; foreach ($d in $env:APPDATA, $env:LOCALAPPDATA) { [void][IO.Directory]::CreateDirectory($d) } }
function Card($id, $cwd) {
  $j = $cwd -replace '\\', '\\'
  Put "$env:USERPROFILE\.claude\projects\$($cwd -replace '[^a-zA-Z0-9]', '-')\$id.jsonl" "{`"cwd`":`"$j`",`"message`":`"hi`"}`n"
  Put "$env:APPDATA\Claude\claude-code-sessions\acct\org\local_$id.json" "{`"sessionId`":`"local_$id`",`"cliSessionId`":`"$id`",`"cwd`":`"$j`",`"title`":`"$id`"}"
}
function Run { $ErrorActionPreference = 'Continue'; $o = & powershell -NoProfile -ExecutionPolicy Bypass -File $mover @args 2>&1 | Out-String; Write-Host $o; if ($LASTEXITCODE) { throw "failed: $args" }; $o }
function Must($c, $what) { if (-not $c) { throw "FAIL $what" }; Write-Host "ok    $what" }

[AppContext]::SetSwitch('Switch.System.IO.UseLegacyPathHandling', $false); [AppContext]::SetSwitch('Switch.System.IO.BlockLongPaths', $false)
$deep = ('a-long-folder-name\' * 14) + 'deep.txt'
Be 'alice'
$proj = "$env:USERPROFILE\code\app"
Put "$proj\$deep" 'deep'; Card 's1' $proj
Put "$env:USERPROFILE\.claude.json" '{"mcpServers":{"nodeserver":{"command":"node","args":["x"]},"nope":{"command":"not-a-real-program"}}}'
$o = Run export -Out "$root\usb"; Must ($o -match 'EXPORT DONE: (\S+\.zip)') 'export on the real disk'; $zip = $Matches[1]
Be 'bob'; Card 'n0' $env:USERPROFILE
$o = Run import -Zip $zip
Must ([IO.File]::ReadAllText((L "$root\bob\code\app\$deep")) -eq 'deep') "path of $("$root\bob\code\app\$deep".Length) characters survives"
Must ($o -match 'nope \(user\) : not-a-real-program \| INSTALL FIRST' -and $o -notmatch 'INSTALL FIRST: node') 'real program check'
Must ((Run verify) -match 'VERIFY: 1 of 1') 'verify'
[void](Run disk); Write-Host 'ok    disk reads the real registry and drives'
