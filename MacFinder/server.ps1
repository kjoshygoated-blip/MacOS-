# MacFinder server - tiny local web server + Finder window (Windows 11, no installs needed)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName Microsoft.VisualBasic
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$log = Join-Path $root 'error.log'
$token = [guid]::NewGuid().ToString('N')

$listener = $null
$port = 0
foreach ($p in 48217..48230) {
  try {
    $l = New-Object System.Net.HttpListener
    $l.Prefixes.Add("http://localhost:$p/")
    $l.Start()
    $listener = $l
    $port = $p
    break
  } catch { }
}
if (-not $listener) { 'Could not open a local port.' | Out-File $log; exit 1 }

$mime = @{
  '.html'='text/html; charset=utf-8'; '.png'='image/png'; '.jpg'='image/jpeg'; '.jpeg'='image/jpeg'
  '.gif'='image/gif'; '.webp'='image/webp'; '.svg'='image/svg+xml'; '.bmp'='image/bmp'; '.ico'='image/x-icon'
  '.pdf'='application/pdf'; '.mp4'='video/mp4'; '.webm'='video/webm'; '.m4v'='video/mp4'; '.mov'='video/mp4'
  '.js'='application/javascript; charset=utf-8'; '.css'='text/css; charset=utf-8'; '.mp3'='audio/mpeg'; '.wav'='audio/wav'; '.ogg'='audio/ogg'; '.m4a'='audio/mp4'; '.flac'='audio/flac'
}

$lastPing = Get-Date
$pinged = $false
$quit = $false
$start = Get-Date

function Send($ctx, [byte[]]$bytes, $type, $code = 200) {
  $r = $ctx.Response
  $r.StatusCode = $code
  $r.ContentType = $type
  $r.Headers.Add('Cache-Control', 'no-store')
  $r.ContentLength64 = $bytes.Length
  $r.OutputStream.Write($bytes, 0, $bytes.Length)
  $r.OutputStream.Close()
}

function SendJson($ctx, $obj, $code = 200) {
  $json = ConvertTo-Json -InputObject $obj -Depth 6 -Compress
  Send $ctx ([Text.Encoding]::UTF8.GetBytes($json)) 'application/json; charset=utf-8' $code
}

function Fail($ctx, $msg, $code = 400) { SendJson $ctx @{ error = $msg } $code }

function UniqueName($dir, $name, $isDir, $word) {
  $cand = Join-Path $dir $name
  if (-not (Test-Path -LiteralPath $cand)) { return $cand }
  if ($isDir) { $base = $name; $ext = '' }
  else { $base = [IO.Path]::GetFileNameWithoutExtension($name); $ext = [IO.Path]::GetExtension($name) }
  if ($word) { $base = "$base $word" }
  $i = 1
  while ($true) {
    $n = if ($i -eq 1) { "$base$ext" } else { "$base $i$ext" }
    $cand = Join-Path $dir $n
    if (-not (Test-Path -LiteralPath $cand)) { return $cand }
    $i++
  }
}

function ItemOf($i) {
  return @{
    name = $i.Name
    full = $i.FullName
    dir  = [bool]$i.PSIsContainer
    size = $(if ($i.PSIsContainer) { 0 } else { [int64]$i.Length })
    mod  = $i.LastWriteTime.ToString('s')
  }
}

function Route($ctx) {
  $req = $ctx.Request
  $q = $req.QueryString
  $path = $req.Url.AbsolutePath
  if ($path -like '/apps/*') {
    $name = $path.Substring(6)
    $f = Join-Path (Join-Path $root 'apps') $name
    if (($name -notmatch '^[A-Za-z0-9._-]+$') -or -not (Test-Path -LiteralPath $f -PathType Leaf)) { Fail $ctx 'Not found' 404; return }
    $ext = [IO.Path]::GetExtension($f).ToLower()
    $type = if ($mime.ContainsKey($ext)) { $mime[$ext] } else { 'application/octet-stream' }
    Send $ctx ([IO.File]::ReadAllBytes($f)) $type
    return
  }
  if ($q['t'] -ne $token) { Fail $ctx 'Forbidden' 403; return }

  switch ($path) {

    '/' {
      $b = [IO.File]::ReadAllBytes((Join-Path $root 'index.html'))
      Send $ctx $b 'text/html; charset=utf-8'
      return
    }

    '/api/ping' {
      $script:lastPing = Get-Date
      $script:pinged = $true
      SendJson $ctx @{ ok = $true }
      return
    }

    '/api/quit' {
      $script:quit = $true
      SendJson $ctx @{ ok = $true }
      return
    }

    '/api/places' {
      $h = [Environment]::GetFolderPath('UserProfile')
      $defs = @(
        @{ n = (Split-Path $h -Leaf); p = $h; i = 'home' },
        @{ n = 'Desktop'; p = [Environment]::GetFolderPath('Desktop'); i = 'desktop' },
        @{ n = 'Documents'; p = [Environment]::GetFolderPath('MyDocuments'); i = 'doc' },
        @{ n = 'Downloads'; p = (Join-Path $h 'Downloads'); i = 'download' },
        @{ n = 'Pictures'; p = [Environment]::GetFolderPath('MyPictures'); i = 'image' },
        @{ n = 'Music'; p = [Environment]::GetFolderPath('MyMusic'); i = 'music' },
        @{ n = 'Videos'; p = [Environment]::GetFolderPath('MyVideos'); i = 'video' }
      )
      $places = @($defs | Where-Object { $_.p -and (Test-Path -LiteralPath $_.p) })
      $drives = @([IO.DriveInfo]::GetDrives() | Where-Object { $_.IsReady } | ForEach-Object {
        @{
          name  = $_.Name
          label = $(if ($_.VolumeLabel) { $_.VolumeLabel } else { 'Local Disk' })
          total = $_.TotalSize
          free  = $_.AvailableFreeSpace
        }
      })
      SendJson $ctx @{ home = $h; places = $places; drives = $drives }
      return
    }

    '/api/list' {
      $p = $q['path']
      if (-not $p -or -not (Test-Path -LiteralPath $p -PathType Container)) { Fail $ctx 'That folder could not be found.' 404; return }
      $full = [IO.Path]::GetFullPath($p)
      $showHidden = ($q['hidden'] -eq '1')
      $items = New-Object System.Collections.ArrayList
      try {
        foreach ($i in (Get-ChildItem -LiteralPath $full -Force -ErrorAction Stop)) {
          $attr = [int]$i.Attributes
          $hid = (($attr -band 2) -ne 0) -or (($attr -band 4) -ne 0)
          if ($hid -and -not $showHidden) { continue }
          [void]$items.Add((ItemOf $i))
        }
      } catch {
        Fail $ctx 'You do not have permission to open this folder.' 403
        return
      }
      $parent = Split-Path -Parent $full
      if (-not $parent) { $parent = '' }
      SendJson $ctx @{ path = $full; parent = $parent; items = @($items) }
      return
    }

    '/api/search' {
      $p = $q['path']; $term = $q['q']
      if (-not $p -or -not $term) { Fail $ctx 'Missing search.'; return }
      $res = @(Get-ChildItem -LiteralPath $p -Recurse -Filter "*$term*" -ErrorAction SilentlyContinue | Select-Object -First 300)
      $items = @($res | ForEach-Object {
        $o = ItemOf $_
        $o.loc = Split-Path -Parent $_.FullName
        $o
      })
      SendJson $ctx @{ items = $items }
      return
    }

    '/api/open' {
      Start-Process -FilePath $q['path']
      SendJson $ctx @{ ok = $true }
      return
    }

    '/api/mkdir' {
      $target = UniqueName $q['path'] 'untitled folder' $true ''
      New-Item -ItemType Directory -Path $target | Out-Null
      SendJson $ctx @{ ok = $true; full = $target }
      return
    }

    '/api/rename' {
      $p = $q['path']; $n = $q['name']
      if (-not $n -or $n -match '[\\/:*?"<>|]') { Fail $ctx 'That name is not allowed. Names cannot contain \ / : * ? " < > |'; return }
      $dest = Join-Path (Split-Path -Parent $p) $n
      if ((Test-Path -LiteralPath $dest) -and ($dest -ine $p)) { Fail $ctx "The name `"$n`" is already taken. Please choose a different name."; return }
      Rename-Item -LiteralPath $p -NewName $n
      SendJson $ctx @{ ok = $true; full = $dest }
      return
    }

    '/api/trash' {
      foreach ($p in $q.GetValues('path')) {
        if (Test-Path -LiteralPath $p -PathType Container) {
          [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($p, 'OnlyErrorDialogs', 'SendToRecycleBin')
        } elseif (Test-Path -LiteralPath $p) {
          [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p, 'OnlyErrorDialogs', 'SendToRecycleBin')
        }
      }
      SendJson $ctx @{ ok = $true }
      return
    }

    '/api/paste' {
      $dest = $q['dest']; $mode = $q['mode']
      $destFull = [IO.Path]::GetFullPath($dest).TrimEnd('\')
      foreach ($s in $q.GetValues('src')) {
        $isDir = Test-Path -LiteralPath $s -PathType Container
        $name = Split-Path -Leaf $s
        $srcFull = [IO.Path]::GetFullPath($s).TrimEnd('\')
        if ($isDir -and (($destFull -ieq $srcFull) -or $destFull.StartsWith($srcFull + '\', [StringComparison]::OrdinalIgnoreCase))) {
          Fail $ctx "You can't put a folder inside itself."; return
        }
        if ($mode -eq 'move') {
          if ((Split-Path -Parent $srcFull) -ieq $destFull) { continue }
          $target = UniqueName $dest $name $isDir ''
          Move-Item -LiteralPath $s -Destination $target
        } else {
          $target = UniqueName $dest $name $isDir 'copy'
          Copy-Item -LiteralPath $s -Destination $target -Recurse
        }
      }
      SendJson $ctx @{ ok = $true }
      return
    }

    '/api/info' {
      $p = $q['path']
      $i = Get-Item -LiteralPath $p -Force
      $isDir = [bool]$i.PSIsContainer
      $size = [int64]0; $count = 0; $approx = $false
      if ($isDir) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
          foreach ($f in [IO.Directory]::EnumerateFiles($p, '*', [IO.SearchOption]::AllDirectories)) {
            $size += ([IO.FileInfo]$f).Length
            $count++
            if ($sw.ElapsedMilliseconds -gt 2500) { $approx = $true; break }
          }
        } catch { $approx = $true }
      } else { $size = [int64]$i.Length }
      SendJson $ctx @{
        name = $i.Name; full = $i.FullName; dir = $isDir; size = $size; items = $count; approx = $approx
        created = $i.CreationTime.ToString('s'); mod = $i.LastWriteTime.ToString('s')
        where = (Split-Path -Parent $i.FullName)
      }
      return
    }

    '/api/wifi' {
      $cur = ''; $sig = 0; $list = @()
      try {
        $i = (netsh wlan show interfaces) -join "`n"
        if ($i -match '(?m)^\s*SSID\s*:\s*(.+)$') { $cur = $Matches[1].Trim() }
        if ($i -match '(?m)^\s*Signal\s*:\s*(\d+)%') { $sig = [int]$Matches[1] }
        $name = $null; $auth = ''; $best = 0
        foreach ($line in (netsh wlan show networks mode=bssid)) {
          if ($line -match '^SSID \d+ : (.*)$') {
            if ($name) { $list += @{ name = $name; secure = ($auth -ne 'Open'); signal = $best } }
            $name = $Matches[1].Trim(); $auth = ''; $best = 0
          } elseif ($line -match '^\s*Authentication\s*:\s*(.*)$') { $auth = $Matches[1].Trim() }
          elseif ($line -match '^\s*Signal\s*:\s*(\d+)%') { $v = [int]$Matches[1]; if ($v -gt $best) { $best = $v } }
        }
        if ($name) { $list += @{ name = $name; secure = ($auth -ne 'Open'); signal = $best } }
      } catch { }
      $ip = ''
      try { $ip = [string](Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.InterfaceAlias -match 'Wi-?Fi|Ethernet' -and $_.IPAddress -notlike '169.*' } | Select-Object -First 1).IPAddress } catch { }
      $nets = @($list | Where-Object { $_.name })
      SendJson $ctx @{ current = $cur; signal = $sig; networks = $nets; ip = $ip }
      return
    }

    '/api/shell' {
      if ($q['what'] -eq 'trash') { Start-Process -FilePath 'explorer.exe' -ArgumentList 'shell:RecycleBinFolder' }
      SendJson $ctx @{ ok = $true }
      return
    }

    '/api/sysinfo' {
      $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
      $cs = Get-CimInstance Win32_ComputerSystem
      $os = Get-CimInstance Win32_OperatingSystem
      $gpu = Get-CimInstance Win32_VideoController | Select-Object -First 1
      $bat = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
      SendJson $ctx @{
        cpu = ([string]$cpu.Name).Trim(); cores = [int]$cpu.NumberOfCores; threads = [int]$cpu.NumberOfLogicalProcessors
        ram = [int64]$cs.TotalPhysicalMemory; model = [string]$cs.Model; maker = [string]$cs.Manufacturer
        os = [string]$os.Caption; build = [string]$os.BuildNumber; gpu = [string]$gpu.Name
        user = $env:USERNAME; computer = $env:COMPUTERNAME
        battery = $(if ($bat) { [int]$bat.EstimatedChargeRemaining } else { -1 })
        charging = $(if ($bat -and $bat.BatteryStatus -eq 2) { $true } else { $false })
      }
      return
    }

    '/api/exec' {
      $cmd = $q['cmd']; $cwd = $q['cwd']
      if (-not $cwd -or -not (Test-Path -LiteralPath $cwd -PathType Container)) { $cwd = [Environment]::GetFolderPath('UserProfile') }
      $script = "`$ProgressPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; Set-Location -LiteralPath '" + $cwd.Replace("'", "''") + "'; " + $cmd + "; Write-Output ('__CWD__' + (Get-Location).Path)"
      $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
      $psi = New-Object System.Diagnostics.ProcessStartInfo
      $psi.FileName = 'powershell.exe'
      $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand $enc"
      $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
      $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
      $psi.StandardOutputEncoding = [Text.Encoding]::UTF8; $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
      $proc = [System.Diagnostics.Process]::Start($psi)
      $proc.StandardInput.Close()
      $o = $proc.StandardOutput.ReadToEndAsync(); $e = $proc.StandardError.ReadToEndAsync()
      $timed = $false
      if (-not $proc.WaitForExit(20000)) { $timed = $true; try { $proc.Kill() } catch { } }
      $out = ''; $err = ''
      try { $out = [string]$o.Result; $err = [string]$e.Result } catch { }
      $newCwd = $cwd
      $idx = $out.LastIndexOf('__CWD__')
      if ($idx -ge 0) { $newCwd = $out.Substring($idx + 7).Trim(); $out = $out.Substring(0, $idx) }
      if ($timed) { $err += "`n(command timed out after 20s)" }
      SendJson $ctx @{ out = $out; err = $err; cwd = $newCwd }
      return
    }

    '/api/file' {
      $p = $q['path']
      if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { Fail $ctx 'Not found' 404; return }
      $ext = [IO.Path]::GetExtension($p).ToLower()
      $type = if ($mime.ContainsKey($ext)) { $mime[$ext] } else { 'application/octet-stream' }
      $fs = [IO.File]::Open($p, 'Open', 'Read', 'ReadWrite')
      try {
        $r = $ctx.Response
        $r.ContentType = $type
        $r.ContentLength64 = $fs.Length
        $fs.CopyTo($r.OutputStream)
      } finally {
        $fs.Close()
        try { $ctx.Response.OutputStream.Close() } catch { }
      }
      return
    }

    '/api/text' {
      $p = $q['path']
      $fs = [IO.File]::Open($p, 'Open', 'Read', 'ReadWrite')
      try {
        $len = $fs.Length
        $buf = New-Object byte[] 30000
        $n = $fs.Read($buf, 0, $buf.Length)
      } finally { $fs.Close() }
      $txt = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
      SendJson $ctx @{ text = $txt; truncated = ($len -gt 30000) }
      return
    }
  }

  Fail $ctx 'Not found' 404
}

# ---- open the window ----
$url = "http://localhost:$port/?t=$token"
$edge = @("${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe") |
  Where-Object { Test-Path $_ } | Select-Object -First 1
if ($edge) { Start-Process -FilePath $edge -ArgumentList "--app=$url", '--start-fullscreen' }
else { Start-Process $url }

# ---- main loop (stops itself ~30s after the window is closed) ----
$task = $listener.GetContextAsync()
while (-not $quit) {
  if (-not $task.Wait(2000)) {
    $now = Get-Date
    if ($pinged -and (($now - $lastPing).TotalSeconds -gt 30)) { break }
    if ((-not $pinged) -and (($now - $start).TotalSeconds -gt 90)) { break }
    continue
  }
  $ctx = $task.Result
  $task = $listener.GetContextAsync()
  try { Route $ctx }
  catch {
    try { ("{0} {1}" -f (Get-Date), $_.Exception.Message) | Add-Content $log } catch { }
    try { Fail $ctx $_.Exception.Message 500 } catch { }
  }
}
$listener.Stop()
