# Shared helpers for studio.ps1 (server) and gen_one.ps1 (Gemini worker). Windows PowerShell 5.1.
$script:Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$script:GenDir = Join-Path $Root 'generated'
$script:PicDir = Join-Path $Root 'pictures'
$script:RejDir = Join-Path $Root 'rejected'
$script:JobDir = Join-Path $PSScriptRoot '_jobs'
$script:PromptFile = Join-Path $Root 'gemini_prompts\ALL_47_prompts.md'
$script:AnchorFile = 'L1_01_sq_strawberry'     # style anchor: attached as reference to every other picture
foreach ($d in $GenDir, $PicDir, $RejDir, $JobDir) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null } }

function Get-StudioConfig {
  $cfg = @{ model = 'gemini-2.5-flash-image' }
  $p = Join-Path $PSScriptRoot 'studio.config.json'
  if (Test-Path $p) { try { $j = Get-Content $p -Raw | ConvertFrom-Json; if ($j.model) { $cfg.model = [string]$j.model } } catch {} }
  return $cfg
}
# The API key is never printed, logged or sent to the browser. It comes from GEMINI_API_KEY or from tools\.gemini_key.
function Get-GeminiKey {
  $k = $env:GEMINI_API_KEY
  if (-not $k) { $k = [Environment]::GetEnvironmentVariable('GEMINI_API_KEY', 'User') }
  if (-not $k) { $kf = Join-Path $PSScriptRoot '.gemini_key'; if (Test-Path $kf) { $k = (Get-Content $kf -Raw).Trim() } }
  if ($k) { return $k.Trim() } else { return $null }
}
function Get-StudioPrompts {
  $out = @()
  if (-not (Test-Path $PromptFile)) { return $out }
  $md = Get-Content $PromptFile -Raw -Encoding UTF8
  $rx = '(?ms)^## (?<file>L\d_[A-Za-z0-9_]+)\.png\r?\n(?<attach>[^\r\n]*)\r?\n\r?\n```text\r?\n(?<prompt>.*?)\r?\n```'
  foreach ($m in [regex]::Matches($md, $rx)) {
    $file = $m.Groups['file'].Value; $parts = $file.Split('_'); $shape = $parts[2]
    $aspect = @{ sq = '1:1'; tall = '9:16'; wide = '16:9' }[$shape]
    $out += [pscustomobject]@{ file = $file; level = [int]$file.Substring(1, 1); shape = $shape; aspect = $aspect; prompt = $m.Groups['prompt'].Value.Trim()
      useAnchor = ($m.Groups['attach'].Value -like 'Attach*') }
  }
  return $out
}
function Test-SafeName([string]$s) { return ($s -match '^[A-Za-z0-9_\-\.]+$') -and ($s -notmatch '\.\.') }
function Set-JobStatus([string]$file, [hashtable]$obj) {
  $obj.file = $file; $obj.time = (Get-Date).ToString('s')
  ($obj | ConvertTo-Json -Depth 5) | Set-Content -Path (Join-Path $JobDir "$file.json") -Encoding UTF8
}
# Centre-crop an image file to an exact width:height ratio and save it as PNG.
function Save-CroppedPng([string]$src, [string]$dst, [double]$ratio) {
  Add-Type -AssemblyName System.Drawing
  $img = [System.Drawing.Image]::FromFile($src)
  try {
    $w = $img.Width; $h = $img.Height
    if ($w / $h -gt $ratio) { $cw = [int][math]::Round($h * $ratio); $ch = $h } else { $cw = $w; $ch = [int][math]::Round($w / $ratio) }
    $x = [int][math]::Floor(($w - $cw) / 2); $y = [int][math]::Floor(($h - $ch) / 2)
    $bmp = New-Object System.Drawing.Bitmap $cw, $ch
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.DrawImage($img, (New-Object System.Drawing.Rectangle 0, 0, $cw, $ch), (New-Object System.Drawing.Rectangle $x, $y, $cw, $ch), [System.Drawing.GraphicsUnit]::Pixel)
    $g.Dispose()
    $bmp.Save($dst, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    return @{ w = $cw; h = $ch }
  } finally { $img.Dispose() }
}
function Get-ShapeRatio([string]$shape) { return @{ sq = 1.0; tall = 0.5; wide = 2.0 }[$shape] }
