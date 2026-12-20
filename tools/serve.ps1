param([int]$Port = 8123)
# Tiny static file server for local playtesting (127.0.0.1 only). Serves the folder above /tools.
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$mime = @{ '.html'='text/html; charset=utf-8'; '.png'='image/png'; '.jpg'='image/jpeg'; '.jpeg'='image/jpeg';
           '.js'='text/javascript'; '.css'='text/css'; '.json'='application/json'; '.md'='text/plain; charset=utf-8' }
$l = New-Object System.Net.HttpListener
$l.Prefixes.Add("http://127.0.0.1:$Port/")
$l.Start()
Write-Host "Serving $root on http://127.0.0.1:$Port/"
while ($l.IsListening) {
  $ctx = $l.GetContext()
  try {
    $rel = [Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath.TrimStart('/'))
    if ($rel -eq '') { $rel = 'game.html' }
    $path = [IO.Path]::GetFullPath((Join-Path $root $rel))
    if (-not $path.StartsWith($root) -or -not (Test-Path $path -PathType Leaf)) { $ctx.Response.StatusCode = 404 }
    else {
      $ext = [IO.Path]::GetExtension($path).ToLower()
      $ctx.Response.ContentType = $(if ($mime.ContainsKey($ext)) { $mime[$ext] } else { 'application/octet-stream' })
      if ($ext -eq '.mov' -or $ext -eq '.mp4') { $ctx.Response.ContentType = 'video/mp4' }
      $ctx.Response.AddHeader('Accept-Ranges', 'bytes')
      $fi = New-Object IO.FileInfo $path
      $total = $fi.Length
      $start = 0; $end = $total - 1
      $range = $ctx.Request.Headers['Range']
      if ($range -and $range -match 'bytes=(\d*)-(\d*)') {
        if ($Matches[1] -ne '') { $start = [int64]$Matches[1] }
        if ($Matches[2] -ne '') { $end = [int64]$Matches[2] }
        if ($end -ge $total) { $end = $total - 1 }
        $ctx.Response.StatusCode = 206
        $ctx.Response.AddHeader('Content-Range', "bytes $start-$end/$total")
      }
      $len = $end - $start + 1
      $ctx.Response.ContentLength64 = $len
      $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
      try {
        $null = $fs.Seek($start, 'Begin')
        $buf = New-Object byte[] 65536
        $left = $len
        while ($left -gt 0) {
          $n = $fs.Read($buf, 0, [int][Math]::Min($buf.Length, $left))
          if ($n -le 0) { break }
          $ctx.Response.OutputStream.Write($buf, 0, $n)
          $left -= $n
        }
      } finally { $fs.Close() }
    }
  } catch { $ctx.Response.StatusCode = 500 }
  $ctx.Response.Close()
}
