#Requires -Version 5.1
<#
.SYNOPSIS
  Phantom Blade Zero - Boss Rematch Save Manager (Zero-Dependency Portable Edition)
  Uses only built-in Windows PowerShell 5.1 + .NET TcpListener + Microsoft Edge (--app mode).
  Zero Python, zero external runtimes, zero Administrator privileges required.
#>
param(
    [switch]$NoBrowser
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$AppDir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir     = Split-Path -Parent $AppDir
$DataDir     = Join-Path $RootDir "data"
$ManifestPath = Join-Path $DataDir "manifest.json"
$BackupsDir  = Join-Path $RootDir "backups"
$AutoBakDir  = Join-Path $BackupsDir "auto_before_switch"
$PrefsPath   = Join-Path $AppDir "user_prefs.json"
$IndexPath   = Join-Path $AppDir "index.html"
$Utf8NoBom   = New-Object System.Text.UTF8Encoding($false)

function Read-Utf8Text([string]$Path) {
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8Text([string]$Path, [string]$Content) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path $dir)) { [System.IO.Directory]::CreateDirectory($dir) | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
}

function Get-FileSha256([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try {
            $hash = $sha.ComputeHash($fs)
            return ([System.BitConverter]::ToString($hash)).Replace("-", "").ToUpperInvariant()
        } finally {
            $fs.Dispose()
        }
    } finally {
        $sha.Dispose()
    }
}

function Test-GameRunning {
    try {
        $procs = Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.ProcessName -ieq "PBZ" -or $_.ProcessName -ieq "PBZ-Win64-Shipping" -or $_.ProcessName -ieq "ProjectPBZ-Win64-Shipping"
        }
        return (@($procs).Count -gt 0)
    } catch {
        return $false
    }
}

function Load-Manifest {
    if (-not (Test-Path $ManifestPath)) {
        throw "找不到数据清单 data\manifest.json，请确认压缩包已完整解压。"
    }
    return (Read-Utf8Text $ManifestPath | ConvertFrom-Json)
}

function Load-Prefs {
    if (Test-Path $PrefsPath) {
        try {
            $obj = Read-Utf8Text $PrefsPath | ConvertFrom-Json
            if ($null -eq $obj.PSObject.Properties["favorites"]) { $obj | Add-Member -NotePropertyName favorites -NotePropertyValue @("08","65","24","30","41","49","60","61") }
            if ($null -eq $obj.PSObject.Properties["last_switched"]) { $obj | Add-Member -NotePropertyName last_switched -NotePropertyValue $null }
            if ($null -eq $obj.PSObject.Properties["selected_save_dir"]) { $obj | Add-Member -NotePropertyName selected_save_dir -NotePropertyValue "" }
            if ($null -eq $obj.PSObject.Properties["custom_dirs"]) { $obj | Add-Member -NotePropertyName custom_dirs -NotePropertyValue @() }
            if ($null -eq $obj.PSObject.Properties["logs"]) { $obj | Add-Member -NotePropertyName logs -NotePropertyValue @() }
            return $obj
        } catch {}
    }
    return [PSCustomObject]@{
        favorites         = @("08", "65", "24", "30", "41", "49", "60", "61")
        last_switched     = $null
        selected_save_dir = ""
        custom_dirs       = @()
        logs              = @()
    }
}

function Save-Prefs($Prefs) {
    $json = $Prefs | ConvertTo-Json -Depth 10
    Write-Utf8Text $PrefsPath $json
}

function Add-Log($Prefs, [string]$Message, [string]$Level = "info") {
    $entry = [PSCustomObject]@{
        time    = (Get-Date).ToString("HH:mm:ss")
        level   = $Level
        message = $Message
    }
    $list = New-Object System.Collections.ArrayList
    [void]$list.Add($entry)
    foreach ($old in @($Prefs.logs)) {
        if ($list.Count -ge 25) { break }
        if ($null -ne $old) { [void]$list.Add($old) }
    }
    $Prefs.logs = @($list)
}

function Discover-SaveTargets($Prefs) {
    $libraryRoots = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)

    # 1. Steam Registry + libraryfolders.vdf
    try {
        $reg = Get-ItemProperty -Path "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue
        if ($reg -and $reg.SteamPath) {
            $sp = $reg.SteamPath.Replace("/", "\")
            [void]$libraryRoots.Add($sp)
            $vdf = Join-Path $sp "steamapps\libraryfolders.vdf"
            if (Test-Path $vdf) {
                $txt = Read-Utf8Text $vdf
                $matches = [regex]::Matches($txt, '"path"\s+"([^"]+)"')
                foreach ($m in $matches) {
                    $p = $m.Groups[1].Value.Replace("\\", "\")
                    if ($p) { [void]$libraryRoots.Add($p) }
                }
            }
        }
    } catch {}

    # 2. Scan all ready fixed drives for common Steam/Game folders
    try {
        $drives = [System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq "Fixed" -and $_.IsReady }
        foreach ($d in $drives) {
            $root = $d.RootDirectory.FullName.TrimEnd("\")
            foreach ($sub in @("SteamLibrary", "Program Files (x86)\Steam", "Program Files\Steam", "Steam", "Games\Steam")) {
                $cand = Join-Path $root $sub
                if (Test-Path $cand) { [void]$libraryRoots.Add($cand) }
            }
        }
    } catch {}

    $foundDirs = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($lib in $libraryRoots) {
        $sgRoot = Join-Path $lib "steamapps\common\PBZ\ProjectPBZ\Saved\SaveGames\Steam"
        if (Test-Path $sgRoot) {
            foreach ($acc in (Get-ChildItem -Path $sgRoot -Directory -ErrorAction SilentlyContinue)) {
                $sav = Join-Path $acc.FullName "PBZSaveGame.sav"
                if (Test-Path $sav) {
                    [void]$foundDirs.Add($acc.FullName)
                }
            }
        }
    }

    # Include any custom user-selected dirs
    foreach ($cd in @($Prefs.custom_dirs)) {
        if ($cd -and (Test-Path (Join-Path $cd "PBZSaveGame.sav"))) {
            [void]$foundDirs.Add($cd)
        }
    }
    if ($Prefs.selected_save_dir -and (Test-Path (Join-Path $Prefs.selected_save_dir "PBZSaveGame.sav"))) {
        [void]$foundDirs.Add($Prefs.selected_save_dir)
    }

    $targets = @()
    foreach ($dir in ($foundDirs | Sort-Object)) {
        $leaf = Split-Path -Leaf $dir
        $targets += [PSCustomObject]@{
            dir     = $dir
            label   = "Steam 账号 $leaf"
            id_tag  = ($leaf -replace '[^A-Za-z0-9_-]', '_')
        }
    }
    return @($targets)
}

function Get-OriginalBackupPath([string]$IdTag) {
    $safe = if ($IdTag) { $IdTag } else { "default" }
    return (Join-Path (Join-Path $BackupsDir "original_$safe") "PBZSaveGame.sav")
}

function Ensure-OriginalBackup([string]$LiveSavPath, [string]$IdTag, $Manifest, $Prefs) {
    $bakPath = Get-OriginalBackupPath $IdTag
    if (Test-Path $bakPath) {
        return $bakPath
    }
    if (-not (Test-Path $LiveSavPath)) {
        return $null
    }
    # Never treat one of our own Boss pack saves as the player's original backup!
    $liveSha = Get-FileSha256 $LiveSavPath
    $knownShas = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($it in @($Manifest.items)) {
        if ($it.sha256) { [void]$knownShas.Add($it.sha256) }
    }
    if ($knownShas.Contains($liveSha)) {
        return $null
    }
    $bakDir = Split-Path -Parent $bakPath
    if (-not (Test-Path $bakDir)) { [System.IO.Directory]::CreateDirectory($bakDir) | Out-Null }
    [System.IO.File]::Copy($LiveSavPath, $bakPath, $false)
    $bakSha = Get-FileSha256 $bakPath
    if ($bakSha -ne $liveSha) {
        [System.IO.File]::Delete($bakPath)
        throw "自动备份原档时 SHA-256 校验失败，已中止任何写入操作！"
    }
    $meta = [PSCustomObject]@{
        created_at   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        source_path  = $LiveSavPath
        sha256       = $bakSha
        bytes        = (Get-Item $bakPath).Length
    }
    Write-Utf8Text (Join-Path $bakDir "backup_meta.json") ($meta | ConvertTo-Json -Depth 4)
    Add-Log $Prefs "🛡️ 已自动安全备份你的原版存档（SHA-256 校验通过）" "success"
    Save-Prefs $Prefs
    return $bakPath
}

function Backup-LiveBeforeSwitch([string]$LiveSavPath, [string]$OrigSha, $Manifest) {
    if (-not (Test-Path $LiveSavPath)) { return $null }
    $liveSha = Get-FileSha256 $LiveSavPath
    if ($OrigSha -and $liveSha -eq $OrigSha) { return $null }
    foreach ($it in @($Manifest.items)) {
        if ($it.sha256 -eq $liveSha) { return $null }
    }
    if (-not (Test-Path $AutoBakDir)) { [System.IO.Directory]::CreateDirectory($AutoBakDir) | Out-Null }
    $dst = Join-Path $AutoBakDir ("auto_" + (Get-Date).ToString("yyyyMMdd_HHmmss") + ".sav")
    [System.IO.File]::Copy($LiveSavPath, $dst, $true)
    $all = Get-ChildItem -Path $AutoBakDir -Filter "auto_*.sav" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
    if (@($all).Count -gt 10) {
        foreach ($old in ($all | Select-Object -Skip 10)) {
            try { Remove-Item $old.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    }
    return $dst
}

function Atomic-CopySave([string]$SrcPath, [string]$DstPath, [string]$ExpectedSha) {
    $dstDir = Split-Path -Parent $DstPath
    if (-not (Test-Path $dstDir)) { [System.IO.Directory]::CreateDirectory($dstDir) | Out-Null }
    $tmpPath = Join-Path $dstDir (".PBZSaveGame.sav.swap." + $PID)
    try {
        [System.IO.File]::Copy($SrcPath, $tmpPath, $true)
        if ((Get-FileSha256 $tmpPath) -ne $ExpectedSha) {
            throw "临时文件 SHA-256 校验失败，已取消写入。"
        }
        if (Test-Path $DstPath) {
            [System.IO.File]::Replace($tmpPath, $DstPath, $null, $true)
        } else {
            [System.IO.File]::Move($tmpPath, $DstPath)
        }
    } catch [System.UnauthorizedAccessException] {
        throw "存档文件正被占用，请确认《影之刃零》已完全退出至桌面后再试。"
    } catch [System.IO.IOException] {
        throw "存档文件读写受阻（可能被游戏或杀软占用），请确认《影之刃零》已完全退出后再试。"
    } finally {
        if (Test-Path $tmpPath) {
            try { [System.IO.File]::Delete($tmpPath) } catch {}
        }
    }
    if ((Get-FileSha256 $DstPath) -ne $ExpectedSha) {
        throw "写入后最终 SHA-256 校验不一致，请重试！"
    }
}

function Resolve-ActiveTarget($Prefs) {
    $targets = @(Discover-SaveTargets $Prefs)
    $selected = $null
    if ($Prefs.selected_save_dir) {
        $selected = $targets | Where-Object { $_.dir -ieq $Prefs.selected_save_dir } | Select-Object -First 1
    }
    if ($null -eq $selected -and $targets.Count -gt 0) {
        $selected = $targets[0]
        $Prefs.selected_save_dir = $selected.dir
        Save-Prefs $Prefs
    }
    return @{ targets = $targets; selected = $selected }
}

function Build-Status {
    $manifest = Load-Manifest
    $prefs    = Load-Prefs
    $running  = Test-GameRunning
    $resolved = Resolve-ActiveTarget $prefs
    $targets  = @($resolved.targets)
    $selected = $resolved.selected

    # Verify if boss_pack binaries are present (source-only git clone vs Release zip)
    $packAvailable = $false
    if (@($manifest.items).Count -gt 0) {
        $firstRel = $manifest.items[0].file.Replace("/", "\")
        $packAvailable = Test-Path (Join-Path $RootDir $firstRel)
    }

    $liveDir   = if ($selected) { $selected.dir } else { "" }
    $livePath  = if ($liveDir) { Join-Path $liveDir "PBZSaveGame.sav" } else { "" }
    $liveOk    = ($livePath -and (Test-Path $livePath))
    $liveSha   = if ($liveOk) { Get-FileSha256 $livePath } else { "" }
    $liveMtime = if ($liveOk) { (Get-Item $livePath).LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss") } else { "" }

    $origPath  = if ($selected) { Get-OriginalBackupPath $selected.id_tag } else { "" }
    # Auto-backup original save on first detection (safe read-only copy, never overwrites!)
    if ($liveOk -and -not (Test-Path $origPath) -and -not $running) {
        try { [void](Ensure-OriginalBackup $livePath $selected.id_tag $manifest $prefs) } catch {}
    }
    $origOk    = ($origPath -and (Test-Path $origPath))
    $origSha   = if ($origOk) { Get-FileSha256 $origPath } else { "" }

    $activeState = [PSCustomObject]@{ kind = "unknown"; label = "未检测到游戏存档"; dirty = $false }
    if (-not $liveOk) {
        $activeState = [PSCustomObject]@{ kind = "missing"; label = "未找到 PBZSaveGame.sav"; dirty = $false }
    } elseif ($origOk -and $liveSha -eq $origSha) {
        $activeState = [PSCustomObject]@{ kind = "original"; label = "我的原版存档"; dirty = $false }
    } else {
        $matched = $null
        foreach ($it in @($manifest.items)) {
            if ($it.sha256 -eq $liveSha) { $matched = $it; break }
        }
        if ($matched) {
            $activeState = [PSCustomObject]@{
                kind    = "boss_pristine"
                id      = $matched.id
                name_zh = $matched.name_zh
                region  = $matched.region
                label   = $matched.name_zh
                dirty   = $false
            }
        } elseif ($prefs.last_switched) {
            $ls = $prefs.last_switched
            $activeState = [PSCustomObject]@{
                kind    = "boss_dirty"
                id      = $ls.id
                name_zh = $ls.name_zh
                region  = $ls.region
                label   = $ls.name_zh
                dirty   = $true
            }
        } else {
            $activeState = [PSCustomObject]@{ kind = "unknown"; label = "当前本地存档"; dirty = $false }
        }
    }

    return [PSCustomObject]@{
        ok             = $true
        game_running   = $running
        pack_available = $packAvailable
        targets        = @($targets)
        selected_dir   = $liveDir
        live_save_path = $livePath
        live_exists    = $liveOk
        live_mtime     = $liveMtime
        backup_ok      = $origOk
        backup_path    = $origPath
        active         = $activeState
        manifest       = $manifest
        prefs          = $prefs
    }
}

function Invoke-SwitchBoss([string]$BossId) {
    if (Test-GameRunning) {
        throw "检测到《影之刃零》正在运行！游戏仅在启动时读取存档，请先完全退出游戏至桌面再切档。"
    }
    $manifest = Load-Manifest
    $prefs    = Load-Prefs
    $resolved = Resolve-ActiveTarget $prefs
    $selected = $resolved.selected
    if ($null -eq $selected) {
        throw "未定位到游戏存档目录，请先点击右上角「选择存档目录」指定你的 SteamID 存档文件夹。"
    }
    $item = @($manifest.items) | Where-Object { $_.id -eq $BossId } | Select-Object -First 1
    if ($null -eq $item) {
        throw "找不到编号为 $BossId 的 Boss 存档。"
    }
    $srcPath = Join-Path $RootDir ($item.file.Replace("/", "\"))
    if (-not (Test-Path $srcPath)) {
        throw "缺少 Boss 存档文件 $($item.file)！请从 GitHub Releases 下载完整整合包，或使用 stitcher 脚本自行生成。"
    }

    $livePath = Join-Path $selected.dir "PBZSaveGame.sav"
    # Guarantee original backup exists before touching live save!
    $origPath = Ensure-OriginalBackup $livePath $selected.id_tag $manifest $prefs
    $origSha  = if ($origPath -and (Test-Path $origPath)) { Get-FileSha256 $origPath } else { "" }
    $autoBak  = Backup-LiveBeforeSwitch $livePath $origSha $manifest

    Atomic-CopySave $srcPath $livePath $item.sha256

    $prefs.last_switched = [PSCustomObject]@{
        id      = $item.id
        name_zh = $item.name_zh
        region  = $item.region
        time    = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    }
    $bakNote = if ($autoBak) { "（已自动备份上一份进度）" } else { "" }
    Add-Log $prefs "已切换至【$($item.name_zh)】· $($manifest.difficulty_label)$bakNote" "success"
    Save-Prefs $prefs

    return [PSCustomObject]@{
        ok      = $true
        message = "已切换至【$($item.name_zh)】（$($manifest.difficulty_label)），SHA-256 校验通过！现在可启动游戏直接点「继续游戏」。"
        status  = (Build-Status)
    }
}

function Invoke-RestoreOriginal {
    if (Test-GameRunning) {
        throw "检测到《影之刃零》正在运行！请先完全退出游戏至桌面后再还原原档。"
    }
    $manifest = Load-Manifest
    $prefs    = Load-Prefs
    $resolved = Resolve-ActiveTarget $prefs
    $selected = $resolved.selected
    if ($null -eq $selected) {
        throw "未定位到游戏存档目录。"
    }
    $origPath = Get-OriginalBackupPath $selected.id_tag
    if (-not (Test-Path $origPath)) {
        throw "未找到当前账号的原版备份文件！"
    }
    $livePath = Join-Path $selected.dir "PBZSaveGame.sav"
    $origSha  = Get-FileSha256 $origPath
    [void](Backup-LiveBeforeSwitch $livePath $origSha $manifest)

    Atomic-CopySave $origPath $livePath $origSha
    $prefs.last_switched = $null
    Add-Log $prefs "🛡️ 已一键还原【我的原版存档】（SHA-256 100% 一致）" "success"
    Save-Prefs $prefs

    return [PSCustomObject]@{
        ok      = $true
        message = "已完整还原你的原版存档！（SHA-256 校验 100% 一致）"
        status  = (Build-Status)
    }
}

function Invoke-BrowseSaveDir {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "请选择包含 PBZSaveGame.sav 的文件夹（通常位于 PBZ\ProjectPBZ\Saved\SaveGames\Steam\<你的SteamID>\）"
    $dlg.ShowNewFolderButton = $false
    $res = $dlg.ShowDialog()
    if ($res -ne [System.Windows.Forms.DialogResult]::OK) {
        return [PSCustomObject]@{ ok = $true; cancelled = $true; status = (Build-Status) }
    }
    $chosen = $dlg.SelectedPath
    if (-not (Test-Path (Join-Path $chosen "PBZSaveGame.sav"))) {
        throw "所选目录内未找到 PBZSaveGame.sav，请进入具体的 17 位 SteamID 子目录后再确认。"
    }
    $prefs = Load-Prefs
    $prefs.selected_save_dir = $chosen
    $cdirs = New-Object System.Collections.ArrayList
    foreach ($d in @($prefs.custom_dirs)) { if ($d -and $d -ine $chosen) { [void]$cdirs.Add($d) } }
    [void]$cdirs.Add($chosen)
    $prefs.custom_dirs = @($cdirs)
    Add-Log $prefs "已手动指定存档目录：$chosen" "info"
    Save-Prefs $prefs
    return [PSCustomObject]@{
        ok      = $true
        message = "已切换目标存档目录，并完成安全备份检查！"
        status  = (Build-Status)
    }
}

function Send-HttpResponse($Stream, [int]$StatusCode, [string]$StatusText, [string]$ContentType, [byte[]]$BodyBytes) {
    $header = "HTTP/1.1 $StatusCode $StatusText`r`n" +
              "Content-Type: $ContentType`r`n" +
              "Content-Length: $($BodyBytes.Length)`r`n" +
              "Cache-Control: no-store`r`n" +
              "Connection: close`r`n`r`n"
    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($header)
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    if ($BodyBytes.Length -gt 0) {
        $Stream.Write($BodyBytes, 0, $BodyBytes.Length)
    }
    $Stream.Flush()
}

function Send-Json($Stream, $Obj, [int]$Code = 200) {
    $statusText = if ($Code -eq 200) { "OK" } elseif ($Code -eq 400) { "Bad Request" } else { "Internal Server Error" }
    $json = $Obj | ConvertTo-Json -Depth 12 -Compress
    $bytes = $Utf8NoBom.GetBytes($json)
    Send-HttpResponse $Stream $Code $statusText "application/json; charset=utf-8" $bytes
}

function Launch-DesktopWindow([string]$Url) {
    $profileDir = Join-Path $AppDir ".edge_app_profile"
    if (-not (Test-Path $profileDir)) { [System.IO.Directory]::CreateDirectory($profileDir) | Out-Null }
    $candidates = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Google\Chrome\Application\chrome.exe"
    )
    foreach ($exe in $candidates) {
        if (Test-Path $exe) {
            Start-Process -FilePath $exe -ArgumentList @(
                "--app=$Url",
                "--user-data-dir=$profileDir",
                "--window-size=1280,850",
                "--disable-extensions"
            )
            return
        }
    }
    Start-Process $Url
}

# Bind ephemeral port on 127.0.0.1 using TcpListener (zero Admin/URLACL required!)
$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
$listener.Start()
$port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
$url  = "http://127.0.0.1:$port/"

if (-not $NoBrowser) {
    Launch-DesktopWindow $url
} else {
    Write-Output "PBZ Portable Boss Manager listening at $url"
}

$lastPing     = [DateTime]::UtcNow
$hasConnected = $false
$startTime    = [DateTime]::UtcNow
$shouldStop   = $false

try {
    while (-not $shouldStop) {
        if (-not $listener.Pending()) {
            if (-not $NoBrowser) {
                $now = [DateTime]::UtcNow
                if ($hasConnected -and ($now - $lastPing).TotalSeconds -gt 15) { break }
                if (-not $hasConnected -and ($now - $startTime).TotalSeconds -gt 60) { break }
            }
            Start-Sleep -Milliseconds 35
            continue
        }

        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 5000
            $client.SendTimeout    = 5000
            $stream = $client.GetStream()

            # Read HTTP headers byte-by-byte until \r\n\r\n
            $ms = New-Object System.IO.MemoryStream
            $buf = New-Object byte[] 4096
            $headerEnd = -1
            while ($headerEnd -lt 0 -and $ms.Length -lt 65536) {
                $n = $stream.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                $ms.Write($buf, 0, $n)
                $arr = $ms.ToArray()
                for ($i = 0; $i -le $arr.Length - 4; $i++) {
                    if ($arr[$i] -eq 13 -and $arr[$i+1] -eq 10 -and $arr[$i+2] -eq 13 -and $arr[$i+3] -eq 10) {
                        $headerEnd = $i + 4
                        break
                    }
                }
            }
            if ($headerEnd -lt 0) { continue }

            $rawAll = $ms.ToArray()
            $headerStr = [System.Text.Encoding]::ASCII.GetString($rawAll, 0, $headerEnd)
            $lines = $headerStr -split "`r`n"
            $reqParts = $lines[0] -split " "
            $method = $reqParts[0]
            $path   = ($reqParts[1] -split "\?")[0]

            $contentLength = 0
            foreach ($line in $lines) {
                if ($line -match '^(?i)Content-Length:\s*(\d+)') {
                    $contentLength = [int]$matches[1]
                }
            }

            $bodyMs = New-Object System.IO.MemoryStream
            $alreadyBody = $rawAll.Length - $headerEnd
            if ($alreadyBody -gt 0) { $bodyMs.Write($rawAll, $headerEnd, $alreadyBody) }
            while ($bodyMs.Length -lt $contentLength) {
                $need = [Math]::Min($buf.Length, $contentLength - [int]$bodyMs.Length)
                $n = $stream.Read($buf, 0, $need)
                if ($n -le 0) { break }
                $bodyMs.Write($buf, 0, $n)
            }
            $bodyText = if ($contentLength -gt 0) {
                [System.Text.Encoding]::UTF8.GetString($bodyMs.ToArray(), 0, [Math]::Min($contentLength, [int]$bodyMs.Length))
            } else { "" }

            $lastPing     = [DateTime]::UtcNow
            $hasConnected = $true

            try {
                if ($method -eq "GET" -and ($path -eq "/" -or $path -eq "/index.html")) {
                    $htmlBytes = [System.IO.File]::ReadAllBytes($IndexPath)
                    Send-HttpResponse $stream 200 "OK" "text/html; charset=utf-8" $htmlBytes
                } elseif ($method -eq "GET" -and $path -eq "/api/status") {
                    Send-Json $stream (Build-Status) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/ping") {
                    Send-Json $stream ([PSCustomObject]@{ ok = $true }) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/switch") {
                    $body = $bodyText | ConvertFrom-Json
                    Send-Json $stream (Invoke-SwitchBoss ([string]$body.id)) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/reset_current") {
                    $prefs = Load-Prefs
                    if (-not $prefs.last_switched) { throw "当前尚未切入任何 Boss 档，无需重置。" }
                    $res = Invoke-SwitchBoss ([string]$prefs.last_switched.id)
                    $res.message = "已将【$($prefs.last_switched.name_zh)】一键重置回纯净初见门前状态！"
                    Send-Json $stream $res 200
                } elseif ($method -eq "POST" -and $path -eq "/api/restore_original") {
                    Send-Json $stream (Invoke-RestoreOriginal) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/select_dir") {
                    $body = $bodyText | ConvertFrom-Json
                    $prefs = Load-Prefs
                    $prefs.selected_save_dir = [string]$body.dir
                    Save-Prefs $prefs
                    Send-Json $stream ([PSCustomObject]@{ ok = $true; status = (Build-Status) }) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/browse_dir") {
                    Send-Json $stream (Invoke-BrowseSaveDir) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/favorite") {
                    $body = $bodyText | ConvertFrom-Json
                    $bid  = [string]$body.id
                    $prefs = Load-Prefs
                    $favs = New-Object System.Collections.ArrayList
                    foreach ($f in @($prefs.favorites)) { if ($f) { [void]$favs.Add([string]$f) } }
                    if ($favs.Contains($bid)) { [void]$favs.Remove($bid) } else { [void]$favs.Add($bid) }
                    $prefs.favorites = @($favs)
                    Save-Prefs $prefs
                    Send-Json $stream ([PSCustomObject]@{ ok = $true; favorites = @($favs) }) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/open_dir") {
                    $body = $bodyText | ConvertFrom-Json
                    $which = [string]$body.which
                    $prefs = Load-Prefs
                    $resolved = Resolve-ActiveTarget $prefs
                    $targetDir = switch ($which) {
                        "live"   { if ($resolved.selected) { $resolved.selected.dir } else { $RootDir } }
                        "backup" { if (-not (Test-Path $BackupsDir)) { [System.IO.Directory]::CreateDirectory($BackupsDir) | Out-Null }; $BackupsDir }
                        default  { $RootDir }
                    }
                    if (Test-Path $targetDir) { Start-Process explorer.exe $targetDir }
                    Send-Json $stream ([PSCustomObject]@{ ok = $true }) 200
                } elseif ($method -eq "POST" -and $path -eq "/api/shutdown") {
                    Send-Json $stream ([PSCustomObject]@{ ok = $true }) 200
                    $shouldStop = $true
                } else {
                    Send-HttpResponse $stream 404 "Not Found" "text/plain; charset=utf-8" ($Utf8NoBom.GetBytes("Not Found"))
                }
            } catch {
                Send-Json $stream ([PSCustomObject]@{ ok = $false; error = $_.Exception.Message }) 400
            }
        } finally {
            $client.Close()
        }
    }
} finally {
    $listener.Stop()
}
