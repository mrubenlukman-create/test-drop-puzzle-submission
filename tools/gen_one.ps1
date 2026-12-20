param([Parameter(Mandatory)][string]$File, [int]$Count = 1)
# Worker: asks Gemini for ONE picture from gemini_prompts\ALL_47_prompts.md and saves the result in generated\ (never straight into pictures\).
# Started by studio.ps1 when you press "Generate". Needs your own key: GEMINI_API_KEY or tools\.gemini_key.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'studio_common.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
function Fail([string]$msg) { Set-JobStatus $File @{ state = 'error'; message = $msg }; exit 1 }

if (-not (Test-SafeName $File)) { Fail 'Bad file name.' }
$key = Get-GeminiKey
if (-not $key) { Fail 'No Gemini API key found. Put it in the GEMINI_API_KEY environment variable, or in tools\.gemini_key (one line).' }
$p = Get-StudioPrompts | Where-Object { $_.file -eq $File } | Select-Object -First 1
if (-not $p) { Fail "No prompt for $File in gemini_prompts\ALL_47_prompts.md." }
$cfg = Get-StudioConfig
Set-JobStatus $File @{ state = 'running'; message = "Asking $($cfg.model) ..." }

# Reference image = the approved anchor (strawberry), shrunk so the request stays small.
$parts = @(@{ text = $p.prompt })
$anchor = Join-Path $PicDir "$AnchorFile.png"
if ($p.useAnchor -and (Test-Path $anchor)) {
  Add-Type -AssemblyName System.Drawing
  $im = [System.Drawing.Image]::FromFile($anchor)
  $sc = [math]::Min(1.0, 768.0 / [math]::Max($im.Width, $im.Height))
  $bmp = New-Object System.Drawing.Bitmap ([int]($im.Width * $sc)), ([int]($im.Height * $sc))
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($im, 0, 0, $bmp.Width, $bmp.Height); $g.Dispose(); $im.Dispose()
  $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  $parts += @{ inline_data = @{ mime_type = 'image/png'; data = [Convert]::ToBase64String($ms.ToArray()) } }
}

$url = "https://generativelanguage.googleapis.com/v1beta/models/$($cfg.model):generateContent"
function Invoke-Gemini($body) {
  $json = $body | ConvertTo-Json -Depth 12 -Compress
  $bytes = [Text.Encoding]::UTF8.GetBytes($json)
  return Invoke-RestMethod -Uri $url -Method Post -ContentType 'application/json; charset=utf-8' -Headers @{ 'x-goog-api-key' = $key } -Body $bytes -TimeoutSec 240
}
function Get-ErrText($e) {
  $t = $e.Exception.Message
  try { $sr = New-Object IO.StreamReader($e.Exception.Response.GetResponseStream()); $t = $t + ' ' + $sr.ReadToEnd() } catch {}
  return ($t -replace [regex]::Escape($key), '[key]')
}

$saved = @()
for ($n = 1; $n -le $Count; $n++) {
  Set-JobStatus $File @{ state = 'running'; message = "Generating image $n of $Count ..." }
  $resp = $null
  try {
    $resp = Invoke-Gemini @{ contents = @(@{ parts = $parts }); generationConfig = @{ responseModalities = @('IMAGE'); imageConfig = @{ aspectRatio = $p.aspect } } }
  } catch {
    $first = Get-ErrText $_
    if ($first -match '400') {   # some models want TEXT+IMAGE and no imageConfig; try once more in that shape
      try { $resp = Invoke-Gemini @{ contents = @(@{ parts = $parts }); generationConfig = @{ responseModalities = @('TEXT', 'IMAGE') } } }
      catch { Fail ("Gemini error: " + (Get-ErrText $_)) }
    } else { Fail "Gemini error: $first" }
  }
  $found = $false
  foreach ($c in @($resp.candidates)) { foreach ($part in @($c.content.parts)) {
    $d = $null; if ($part.inlineData) { $d = $part.inlineData.data } elseif ($part.inline_data) { $d = $part.inline_data.data }
    if ($d) {
      $name = "{0}__{1}_{2}.png" -f $File, (Get-Date -Format 'yyyyMMdd_HHmmss'), $n
      $raw = [Convert]::FromBase64String($d); $tmp = Join-Path $GenDir "$name.tmp"
      [IO.File]::WriteAllBytes($tmp, $raw)
      Add-Type -AssemblyName System.Drawing
      $im = [System.Drawing.Image]::FromFile($tmp); $im.Save((Join-Path $GenDir $name), [System.Drawing.Imaging.ImageFormat]::Png); $im.Dispose(); Remove-Item $tmp
      $saved += $name; $found = $true
    } } }
  if (-not $found) { $why = ''; try { $why = ($resp.candidates[0].finishReason, $resp.promptFeedback.blockReason) -join ' ' } catch {}; Fail "Gemini returned no image. $why" }
}
Set-JobStatus $File @{ state = 'done'; message = "$($saved.Count) image(s) ready. Accept one, or reject it with a reason."; outputs = @($saved) }
