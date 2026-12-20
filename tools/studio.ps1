param([int]$Port = 8123)
# Local studio server (127.0.0.1 only): serves the game + tools/studio.html and a small API for
#   - generating pictures with Gemini from gemini_prompts\ALL_47_prompts.md (one at a time, only when you press Generate)
#   - accepting / rejecting candidates (rejects are kept in rejected\ with your reason: material for the write-up)
#   - saving levels.json from the level editor
. (Join-Path $PSScriptRoot 'studio_common.ps1')
$mime = @{ '.html'='text/html; charset=utf-8'; '.png'='image/png'; '.jpg'='image/jpeg'; '.jpeg'='image/jpeg'; '.webp'='image/webp';
           '.js'='text/javascript; charset=utf-8'; '.css'='text/css'; '.json'='application/json; charset=utf-8'; '.md'='text/plain; charset=utf-8' }
$l = New-Object System.Net.HttpListener
$l.Prefixes.Add("http://127.0.0.1:$Port/")
$l.Start()
Write-Host "Studio on http://127.0.0.1:$Port/tools/studio.html  (game: http://127.0.0.1:$Port/game.html)"

function Send-Json($ctx, $obj, [int]$code = 200) {
  $json = ConvertTo-Json -InputObject $obj -Depth 8 -Compress
  $b = [Text.Encoding]::UTF8.GetBytes($json)
  $ctx.Response.StatusCode = $code; $ctx.Response.ContentType = 'application/json; charset=utf-8'
  $ctx.Response.AddHeader('Cache-Control', 'no-store')
  $ctx.Response.ContentLength64 = $b.Length; $ctx.Response.OutputStream.Write($b, 0, $b.Length)
}
function Read-Body($ctx) { $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8); $t = $sr.ReadToEnd(); if ($t) { return $t | ConvertFrom-Json } else { return $null } }
function Get-PicInfo([string]$name) {
  $p = Join-Path $PicDir "$name.png"; if (-not (Test-Path $p)) { return $null }
  Add-Type -AssemblyName System.Drawing
  try { $i = [System.Drawing.Image]::FromFile($p); $r = @{ w = $i.Width; h = $i.Height; kb = [int]((Get-Item $p).Length / 1024) }; $i.Dispose(); return $r } catch { return $null }
}
function Get-State {
  $cfg = Get-StudioConfig; $items = @()
  foreach ($p in Get-StudioPrompts) {
    $cand = @(Get-ChildItem $GenDir -Filter "$($p.file)__*.png" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object { $_.Name })
    $job = $null; $jp = Join-Path $JobDir "$($p.file).json"; if (Test-Path $jp) { try { $job = Get-Content $jp -Raw | ConvertFrom-Json } catch {} }
    $items += @{ file = $p.file; level = $p.level; shape = $p.shape; aspect = $p.aspect; prompt = $p.prompt; useAnchor = $p.useAnchor; picture = (Get-PicInfo $p.file); candidates = $cand; job = $job }
  }
  $rej = @(Get-ChildItem $RejDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.png', '.jpg', '.jpeg', '.webp' }).Count
  return @{ keyPresent = [bool](Get-GeminiKey); model = $cfg.model; items = $items; rejectedCount = $rej; anchor = $AnchorFile }
}

while ($l.IsListening) {
  $ctx = $l.GetContext()
  try {
    $req = $ctx.Request; $path = $req.Url.AbsolutePath
    # Only this machine, and only pages served by this server may call the API (blocks other websites from reaching it).
    if ($path -like '/api/*') {
      if ($req.HttpMethod -ne 'GET' -and $req.Headers['X-Studio'] -ne '1') { Send-Json $ctx @{ error = 'forbidden' } 403; $ctx.Response.Close(); continue }
      switch -Wildcard ($path) {
        '/api/state' { Send-Json $ctx (Get-State) }
        '/api/generate' {
          $b = Read-Body $ctx; $file = [string]$b.file; $count = [int]$(if ($b.count) { $b.count } else { 1 }); if ($count -lt 1) { $count = 1 }; if ($count -gt 4) { $count = 4 }
          if (-not (Test-SafeName $file)) { Send-Json $ctx @{ error = 'bad file' } 400 }
          elseif (-not (Get-GeminiKey)) { Send-Json $ctx @{ error = 'No Gemini API key. Put it in the GEMINI_API_KEY environment variable or in tools\.gemini_key, then restart the studio.' } 400 }
          else {
            $jp = Join-Path $JobDir "$file.json"; $busy = $false
            if (Test-Path $jp) { try { $j = Get-Content $jp -Raw | ConvertFrom-Json; if ($j.state -eq 'running' -and ((Get-Date) - [datetime]$j.time).TotalMinutes -lt 6) { $busy = $true } } catch {} }
            if ($busy) { Send-Json $ctx @{ error = 'Already running.' } 409 }
            else {
              Set-JobStatus $file @{ state = 'running'; message = 'Starting ...' }
              Start-Process -WindowStyle Hidden -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'gen_one.ps1'), '-File', $file, '-Count', $count) | Out-Null
              Send-Json $ctx @{ ok = $true }
            }
          }
        }
        '/api/accept' {
          $b = Read-Body $ctx; $file = [string]$b.file; $cand = [string]$b.candidate
          $pr = Get-StudioPrompts | Where-Object { $_.file -eq $file } | Select-Object -First 1
          if (-not (Test-SafeName $file) -or -not (Test-SafeName $cand) -or -not $pr -or -not $cand.StartsWith("$file`__") -or -not (Test-Path (Join-Path $GenDir $cand))) { Send-Json $ctx @{ error = 'bad request' } 400 }
          else {
            $dst = Join-Path $PicDir "$file.png"
            if (Test-Path $dst) { Move-Item $dst (Join-Path $RejDir ("{0}__replaced_{1}.png" -f $file, (Get-Date -Format 'yyyyMMdd_HHmmss'))) -Force
              Add-Content (Join-Path $RejDir 'reasons.md') ("- {0}: replaced by a newer version (kept for the write-up)" -f $file) -Encoding UTF8 }
            $sz = Save-CroppedPng (Join-Path $GenDir $cand) $dst (Get-ShapeRatio $pr.shape)
            Send-Json $ctx @{ ok = $true; w = $sz.w; h = $sz.h }
          }
        }
        '/api/reject' {
          $b = Read-Body $ctx; $file = [string]$b.file; $cand = [string]$b.candidate; $why = ([string]$b.reason).Trim() -replace '[\r\n]+', ' '
          if (-not (Test-SafeName $file) -or -not (Test-SafeName $cand) -or -not $cand.StartsWith("$file`__") -or -not (Test-Path (Join-Path $GenDir $cand))) { Send-Json $ctx @{ error = 'bad request' } 400 }
          else {
            Move-Item (Join-Path $GenDir $cand) (Join-Path $RejDir $cand) -Force
            Add-Content (Join-Path $RejDir 'reasons.md') ("- {0}: {1}" -f $cand, $(if ($why) { $why } else { '(no reason given)' })) -Encoding UTF8
            Send-Json $ctx @{ ok = $true }
          }
        }
        '/api/levels' {
          $lp = Join-Path $Root 'levels.json'
          if ($req.HttpMethod -eq 'GET') {
            if (Test-Path $lp) { $b = [Text.Encoding]::UTF8.GetBytes((Get-Content $lp -Raw -Encoding UTF8)); $ctx.Response.ContentType = 'application/json; charset=utf-8'; $ctx.Response.ContentLength64 = $b.Length; $ctx.Response.OutputStream.Write($b, 0, $b.Length) }
            else { Send-Json $ctx @{ levels = $null } }
          } else {
            $sr = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8); $raw = $sr.ReadToEnd()
            try { $o = $raw | ConvertFrom-Json; if (-not $o.levels -or @($o.levels).Count -lt 1) { throw 'no levels' } } catch { Send-Json $ctx @{ error = 'invalid levels json' } 400; break }
            if (Test-Path $lp) { Copy-Item $lp (Join-Path $Root 'levels.backup.json') -Force }
            [IO.File]::WriteAllText($lp, $raw, (New-Object Text.UTF8Encoding $false)); Send-Json $ctx @{ ok = $true }
          }
        }
        '/api/levels/reset' { $lp = Join-Path $Root 'levels.json'; if (Test-Path $lp) { Move-Item $lp (Join-Path $Root 'levels.backup.json') -Force }; Send-Json $ctx @{ ok = $true } }
        default { Send-Json $ctx @{ error = 'not found' } 404 }
      }
    } else {
      $rel = [Uri]::UnescapeDataString($path.TrimStart('/')); if ($rel -eq '') { $rel = 'tools/studio.html' }
      $full = [IO.Path]::GetFullPath((Join-Path $Root $rel))
      $blocked = ($full -like '*\tools\.gemini_key') -or ($full -like '*\tools\_jobs\*') -or ($full -like '*\_archive_v1\*') -or ($full -like '*\reference\*.mov')
      if (-not $full.StartsWith($Root) -or $blocked -or -not (Test-Path $full -PathType Leaf)) { $ctx.Response.StatusCode = 404 }
      else {
        $ext = [IO.Path]::GetExtension($full).ToLower()
        $ctx.Response.ContentType = $(if ($mime.ContainsKey($ext)) { $mime[$ext] } else { 'application/octet-stream' })
        if ($ext -in '.png', '.json', '.html', '.js') { $ctx.Response.AddHeader('Cache-Control', 'no-store') }
        $bytes = [IO.File]::ReadAllBytes($full); $ctx.Response.ContentLength64 = $bytes.Length; $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
      }
    }
  } catch { try { $ctx.Response.StatusCode = 500 } catch {} }
  try { $ctx.Response.Close() } catch {}
}
