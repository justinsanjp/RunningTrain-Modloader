<#
.SYNOPSIS
  Installs RTModLoader (and UE4SS, which it runs on) into RUNNING TRAIN.

.DESCRIPTION
  Everything this writes is additive. No file shipped with the game is
  replaced or edited: UE4SS and the loader go into new folders, and mods live
  in a new Mods directory. Uninstalling removes what this installer added.
  To remove RTModLoader while keeping UE4SS and its other mods/settings, run
  with -Uninstall -KeepUE4SS.

  UE 5.7 support is only in UE4SS's *experimental* build, not the stable
  release, so that is what -InstallUE4SS fetches.

.PARAMETER GamePath
  The game folder (the one holding RunningTrain.exe). Found automatically from
  the Steam library if omitted.

.PARAMETER InstallUE4SS
  Download and install UE4SS experimental as well. Leave it off if UE4SS is
  already there.

.PARAMETER Uninstall
  Remove RTModLoader. UE4SS is also removed if this script installed it, unless
  -KeepUE4SS is specified.

.PARAMETER KeepUE4SS
  Use with -Uninstall to remove RTModLoader while keeping UE4SS, its other mods,
  and its settings.

.EXAMPLE
  .\install.ps1 -InstallUE4SS

.EXAMPLE
  .\install.ps1 -Uninstall -KeepUE4SS

.EXAMPLE
  .\install.ps1 -GamePath "C:\Steam\steamapps\common\RUNNING TRAIN"
#>
[CmdletBinding()]
param(
  [string]$GamePath,
  [switch]$InstallUE4SS,
  [switch]$Uninstall,
  [switch]$KeepUE4SS
)

$ErrorActionPreference = 'Stop'
$script:ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

function Write-Step($Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Write-Ok($Message) { Write-Host "    ok   $Message" -ForegroundColor Green }
function Write-Warn2($Message) { Write-Host "    warn $Message" -ForegroundColor Yellow }

function Find-GamePath {
  if ($GamePath) {
    if (-not (Test-Path (Join-Path $GamePath 'RunningTrain.exe'))) {
      throw "No RunningTrain.exe in $GamePath"
    }
    return (Resolve-Path $GamePath).Path
  }

  # Steam records library folders in libraryfolders.vdf; read the paths out of it.
  $candidates = New-Object System.Collections.Generic.List[string]
  $steamRoot = $null
  try {
    $steamRoot = (Get-ItemProperty 'HKCU:\SOFTWARE\Valve\Steam' -ErrorAction Stop).SteamPath
  } catch { }
  if ($steamRoot) {
    $vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
      foreach ($match in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s*"([^"]+)"')) {
        $candidates.Add($match.Groups[1].Value.Replace('\\', '\'))
      }
    }
    $candidates.Add($steamRoot)
  }
  foreach ($drive in (Get-PSDrive -PSProvider FileSystem)) {
    $candidates.Add("$($drive.Name):\SteamLibrary")
    $candidates.Add("$($drive.Name):\Program Files (x86)\Steam")
  }

  foreach ($base in ($candidates | Select-Object -Unique)) {
    $guess = Join-Path $base 'steamapps\common\RUNNING TRAIN'
    if (Test-Path (Join-Path $guess 'RunningTrain.exe')) { return (Resolve-Path $guess).Path }
  }
  throw 'Could not find RUNNING TRAIN. Pass -GamePath "<folder with RunningTrain.exe>".'
}

function Get-UE4SSExperimentalUrl {
  # Pin the build verified in the maintainer's RUNNING TRAIN installation.
  # The upstream tag is mutable, so the exact published SHA-256 is checked below.
  $tag = 'experimental'
  $name = 'UE4SS_v3.0.1-1164-g5e627997.zip'
  $sha256 = '3c72142a383e25e9f9553ac9e4d5677aa572e98cb369cac57200efb2e381e603'
  $url = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/$tag/$name"
  Write-Ok "$tag -> $name"
  return @{ Url = $url; Name = $name; Tag = $tag; Sha256 = $sha256 }
}

function Install-UE4SS($Win64Dir) {
  $info = Get-UE4SSExperimentalUrl
  $temp = Join-Path ([System.IO.Path]::GetTempPath()) ("ue4ss_" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $temp -Force | Out-Null
  $zip = Join-Path $temp $info.Name

  Write-Step "Downloading $($info.Name)"
  Invoke-WebRequest -Uri $info.Url -OutFile $zip -TimeoutSec 600 -UseBasicParsing
  $actualSha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
  if ($actualSha256 -ne $info.Sha256) {
    throw "UE4SS checksum mismatch for $($info.Name). Expected $($info.Sha256), got $actualSha256."
  }
  Write-Ok ("{0:N1} MiB; SHA-256 verified" -f ((Get-Item $zip).Length / 1MB))

  Write-Step 'Extracting into the game'
  $extract = Join-Path $temp 'x'
  Expand-Archive -Path $zip -DestinationPath $extract -Force

  # The archive layout has shifted between UE4SS versions; locate the ue4ss
  # folder and the proxy DLL wherever they ended up.
  $ue4ssDir = Get-ChildItem $extract -Recurse -Directory -Filter 'ue4ss' |
              Select-Object -First 1
  $proxy = Get-ChildItem $extract -Recurse -File |
           Where-Object { $_.Name -in @('dwmapi.dll', 'xinput1_3.dll') } |
           Select-Object -First 1
  if (-not $ue4ssDir) { throw "The UE4SS archive has no ue4ss folder (looked in $extract)." }
  if (-not $proxy) { throw 'The UE4SS archive has no proxy DLL (dwmapi.dll).' }

  Copy-Item $ue4ssDir.FullName -Destination $Win64Dir -Recurse -Force
  Copy-Item $proxy.FullName -Destination $Win64Dir -Force
  Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue

  Write-Ok "UE4SS $($info.Tag) installed ($($proxy.Name) + ue4ss\)"
  Set-Content -Path (Join-Path $Win64Dir 'ue4ss\RTModKit-installed-ue4ss.txt') `
              -Value "Installed by RTModKit on $(Get-Date -Format s). Build: $($info.Name); SHA-256: $($info.Sha256)" `
              -Encoding utf8
}

function Install-Loader($Win64Dir, $ProjectDir) {
  $source = Join-Path $script:ScriptRoot 'RTModLoader'
  if (-not (Test-Path (Join-Path $source 'Scripts\main.lua'))) {
    throw "RTModLoader\Scripts\main.lua not found next to this script ($source)."
  }

  $ue4ssMods = Join-Path $Win64Dir 'ue4ss\Mods'
  if (-not (Test-Path $ue4ssMods)) {
    throw "UE4SS is not installed ($ue4ssMods is missing). Re-run with -InstallUE4SS."
  }

  Write-Step 'Installing RTModLoader'
  $target = Join-Path $ue4ssMods 'RTModLoader'
  if (Test-Path $target) { Remove-Item $target -Recurse -Force }
  Copy-Item $source -Destination $target -Recurse -Force
  Write-Ok $target

  # UE4SS has three ways to enable a mod and which one a build honours has
  # changed over time: mods.json (newer), mods.txt (older), and an enabled.txt
  # inside the mod folder. All three are written so the loader starts regardless.
  $list = Join-Path $ue4ssMods 'mods.txt'
  if (Test-Path $list) {
    # Rebuilt rather than appended to, so the entry ends up in the right place
    # even when an earlier run already added it at the bottom. The trailing
    # "do not move up" comment guards the built-in Keybinds entry, which has to
    # stay last.
    $kept = @(Get-Content $list | Where-Object { $_ -notmatch '^\s*RTModLoader\s*:' })
    $guardIndex = -1
    for ($i = 0; $i -lt $kept.Count; $i++) {
      if ($kept[$i] -match '^\s*;.*do not move up') { $guardIndex = $i; break }
    }
    $rebuilt = New-Object System.Collections.Generic.List[string]
    if ($guardIndex -ge 0) {
      for ($i = 0; $i -lt $guardIndex; $i++) { $rebuilt.Add($kept[$i]) }
      $rebuilt.Add('RTModLoader : 1')
      for ($i = $guardIndex; $i -lt $kept.Count; $i++) { $rebuilt.Add($kept[$i]) }
    } else {
      foreach ($line in $kept) { $rebuilt.Add($line) }
      $rebuilt.Add('RTModLoader : 1')
    }
    Set-Content -Path $list -Value $rebuilt.ToArray() -Encoding utf8
    Write-Ok 'registered in ue4ss\Mods\mods.txt'
  }

  $jsonList = Join-Path $ue4ssMods 'mods.json'
  if (Test-Path $jsonList) {
    # No @() around this. In Windows PowerShell 5.1, wrapping a pipeline that
    # yields one Object[] puts the whole array inside a one-element array, and
    # reading .mod_name off that collection returns every name joined together.
    # Plain assignment keeps the nine objects, and foreach enumerates them.
    $entries = Get-Content $jsonList -Raw | ConvertFrom-Json
    # A typed flat list, added to one item at a time. Handing ConvertTo-Json a
    # nested collection in Windows PowerShell 5.1 serialises the collection
    # object itself ({"value": [...], "Count": n}) instead of a plain array,
    # which corrupts the file UE4SS reads.
    $merged = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $entries) {
      if ($entry.mod_name -ne 'RTModLoader' -and $entry.mod_name -ne 'Keybinds') {
        $merged.Add([pscustomobject]@{ mod_name = $entry.mod_name
                                       mod_enabled = $entry.mod_enabled })
      }
    }
    $merged.Add([pscustomobject]@{ mod_name = 'RTModLoader'; mod_enabled = $true })
    foreach ($entry in $entries) {
      if ($entry.mod_name -eq 'Keybinds') {
        $merged.Add([pscustomobject]@{ mod_name = 'Keybinds'
                                       mod_enabled = $entry.mod_enabled })
      }
    }

    # The JSON is written by hand. ConvertTo-Json in Windows PowerShell 5.1
    # mangles a collection of objects here -- it emits the collection's own
    # wrapper, or folds the items into one object with array-valued properties --
    # and this schema is two fixed fields, so building the text is both shorter
    # and deterministic.
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('[')
    for ($i = 0; $i -lt $merged.Count; $i++) {
      $item = $merged[$i]
      $name = ($item.mod_name -replace '\\', '\\\\') -replace '"', '\"'
      $flag = if ($item.mod_enabled) { 'true' } else { 'false' }
      $comma = if ($i -lt $merged.Count - 1) { ',' } else { '' }
      [void]$sb.AppendLine('    {')
      [void]$sb.AppendLine("        `"mod_name`": `"$name`",")
      [void]$sb.AppendLine("        `"mod_enabled`": $flag")
      [void]$sb.AppendLine("    }$comma")
    }
    [void]$sb.AppendLine(']')
    $json = $sb.ToString()

    # Never write something UE4SS cannot read: round-trip and check the shape.
    $check = $json | ConvertFrom-Json          # see the note above about @()
    $bad = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $check) {
      if ($entry.mod_name -isnot [string]) { $bad.Add($entry) }
    }
    $wellFormed = ($check.Count -eq $merged.Count) -and ($bad.Count -eq 0)
    if (-not $wellFormed) {
      Write-Warn2 'mods.json would have been written malformed - left untouched'
      Write-Warn2 'enabled.txt and mods.txt still enable the loader'
    } else {
      if (-not (Test-Path "$jsonList.rtmodkit-backup")) {
        Copy-Item $jsonList "$jsonList.rtmodkit-backup" -Force
      }
      Set-Content -Path $jsonList -Value $json -Encoding utf8 -NoNewline
      Write-Ok "registered in ue4ss\Mods\mods.json ($($merged.Count) entries)"
    }
  }

  # The GUI console is off by default. On a UE 5.7 build the first question is
  # always whether UE4SS attached at all, and that console answers it - it also
  # hosts the Dumpers tab that writes the .usmap.
  $settings = Join-Path $Win64Dir 'ue4ss\UE4SS-settings.ini'
  if (Test-Path $settings) {
    $ini = Get-Content $settings -Raw
    $before = $ini
    $ini = $ini -replace '(?m)^\s*GuiConsoleEnabled\s*=.*$', 'GuiConsoleEnabled = 1'
    $ini = $ini -replace '(?m)^\s*GuiConsoleVisible\s*=.*$', 'GuiConsoleVisible = 1'
    if ($ini -ne $before) {
      Set-Content -Path $settings -Value $ini -Encoding utf8 -NoNewline
      Write-Ok 'GUI console enabled (toggle in game, see UE4SS-settings.ini)'
    }
  }

  # Where the player's mod packages go.
  $modsDir = Join-Path $ProjectDir 'Mods'
  New-Item -ItemType Directory -Path $modsDir -Force | Out-Null
  $index = Join-Path $modsDir 'mods.txt'
  if (-not (Test-Path $index)) {
    Set-Content -Path $index -Encoding utf8 -Value @(
      '# RTModLoader mod index.',
      '# One mod folder name per line. Lines starting with # are ignored.',
      '# The loader also auto-detects folders, so this file is optional -',
      '# it is the reliable path when directory listing is unavailable.'
    )
  }
  Write-Ok "mods go in $modsDir"

  # LogicMods is where UE4SS mounts cooked paks.
  New-Item -ItemType Directory -Path (Join-Path $ProjectDir 'Content\Paks\LogicMods') -Force | Out-Null
}

function Uninstall-All($Win64Dir, [switch]$KeepUE4SS) {
  Write-Step 'Removing RTModLoader'
  $target = Join-Path $Win64Dir 'ue4ss\Mods\RTModLoader'
  if (Test-Path $target) { Remove-Item $target -Recurse -Force; Write-Ok 'loader removed' }
  else { Write-Warn2 'loader was not installed' }

  $modsDir = Join-Path $Win64Dir 'ue4ss\Mods'
  $list = Join-Path $modsDir 'mods.txt'
  if (Test-Path $list) {
    $kept = Get-Content $list | Where-Object { $_ -notmatch '^\s*RTModLoader\s*:' }
    Set-Content -Path $list -Value $kept -Encoding utf8
    Write-Ok 'de-registered from mods.txt'
  }

  # If UE4SS is being kept, remove the loader from its JSON mod list too.
  $jsonList = Join-Path $modsDir 'mods.json'
  if ($KeepUE4SS -and (Test-Path $jsonList)) {
    try {
      $entries = Get-Content $jsonList -Raw | ConvertFrom-Json
      $remaining = New-Object System.Collections.Generic.List[object]
      $removedLoader = $false
      foreach ($entry in $entries) {
        if ($entry.mod_name -eq 'RTModLoader') {
          $removedLoader = $true
        } else {
          $remaining.Add([pscustomobject]@{ mod_name = $entry.mod_name
                                             mod_enabled = $entry.mod_enabled })
        }
      }
      if ($removedLoader) {
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine('[')
        for ($i = 0; $i -lt $remaining.Count; $i++) {
          $item = $remaining[$i]
          $name = ($item.mod_name -replace '\\', '\\\\') -replace '"', '\\"'
          $flag = if ($item.mod_enabled) { 'true' } else { 'false' }
          $comma = if ($i -lt $remaining.Count - 1) { ',' } else { '' }
          [void]$sb.AppendLine('    {')
          [void]$sb.AppendLine("        `"mod_name`": `"$name`",")
          [void]$sb.AppendLine("        `"mod_enabled`": $flag")
          [void]$sb.AppendLine("    }$comma")
        }
        [void]$sb.AppendLine(']')
        $json = $sb.ToString()
        $check = $json | ConvertFrom-Json
        if ($check.Count -ne $remaining.Count) { throw 'JSON validation failed after removing RTModLoader.' }
        Set-Content -Path $jsonList -Value $json -Encoding utf8 -NoNewline
        Write-Ok 'de-registered from mods.json'
      }
    } catch {
      Write-Warn2 "could not update mods.json; it was left unchanged ($($_.Exception.Message))"
    }
  }

  $marker = Join-Path $Win64Dir 'ue4ss\RTModKit-installed-ue4ss.txt'
  if (Test-Path $marker) {
    if ($KeepUE4SS) {
      Write-Ok 'UE4SS, its other mods, and settings left in place as requested'
    } else {
      Remove-Item (Join-Path $Win64Dir 'ue4ss') -Recurse -Force
      foreach ($dll in @('dwmapi.dll', 'xinput1_3.dll')) {
        $p = Join-Path $Win64Dir $dll
        if (Test-Path $p) { Remove-Item $p -Force }
      }
      Write-Ok 'UE4SS removed (it was installed by this script)'
    }
  } else {
    Write-Warn2 'UE4SS left in place - this script did not install it'
  }
  Write-Host ''
  Write-Host 'Your game Mods folder was left alone.' -ForegroundColor Green
}

# --- main ------------------------------------------------------------------

$game = Find-GamePath
$projectDir = Join-Path $game 'RunningTrain'
$win64 = Join-Path $projectDir 'Binaries\Win64'

Write-Host ''
Write-Step "Game: $game"
if (-not (Test-Path (Join-Path $win64 'RunningTrain-Win64-Shipping.exe'))) {
  throw "Unexpected layout: no shipping exe in $win64"
}

if ($KeepUE4SS -and -not $Uninstall) {
  throw '-KeepUE4SS requires -Uninstall.'
}

if ($Uninstall) {
  Uninstall-All -Win64Dir $win64 -KeepUE4SS:$KeepUE4SS
  exit 0
}

if ($InstallUE4SS) {
  Install-UE4SS $win64
} elseif (-not (Test-Path (Join-Path $win64 'ue4ss'))) {
  Write-Warn2 'UE4SS is not installed. Re-run with -InstallUE4SS.'
  exit 1
} else {
  Write-Ok 'UE4SS already present'
}

Install-Loader $win64 $projectDir

Write-Host ''
Write-Host 'Done.' -ForegroundColor Green
Write-Host ''
Write-Host 'Next:' -ForegroundColor Cyan
Write-Host "  1. Put mod folders into `"$projectDir\Mods`" and list them in mods.txt"
Write-Host '  2. Start the game and press F9 for a loader status dump.'
Write-Host "  3. If something is missing, read $projectDir\Mods\RTModLoader.log"
Write-Host ''
Write-Host 'This game runs UE 5.7, which only UE4SS experimental supports. If the' -ForegroundColor Yellow
Write-Host 'loader never logs anything, UE4SS itself did not attach - that needs' -ForegroundColor Yellow
Write-Host 'updated AOB signatures, not a change to the loader. See docs/TROUBLESHOOTING.md' -ForegroundColor Yellow
