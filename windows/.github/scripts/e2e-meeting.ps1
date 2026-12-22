# A whole meeting on real Windows: a test file stands in for the microphone,
# Hlas writes it to disk, transcribes it locally and puts it into History.
# Then a second recording is killed in the middle and the next start saves it.
param([string]$Exe = "target\release\hlas.exe")
$ErrorActionPreference = "Stop"

$data = Join-Path $env:LOCALAPPDATA "Hlas"
$meetings = Join-Path $data "Meetings"
$history = Join-Path $data "history.json"
New-Item -ItemType Directory -Force -Path $data | Out-Null
Remove-Item $history, $meetings -Recurse -Force -ErrorAction SilentlyContinue
'{"engine":"Local","language":"cs","has_onboarded":true,"output_mode":"smart"}' |
    Set-Content -Encoding UTF8 (Join-Path $data "config.json")

$env:HLAS_FAKE_AUDIO = (Resolve-Path "tests\fixtures\czech-48k.wav").Path
$env:HLAS_SHOW = "meeting"
$hlas = Start-Process -FilePath $Exe -PassThru
$text = ""
for ($i = 0; $i -lt 180; $i++) {
    Start-Sleep -Seconds 1
    if (Test-Path $history) { $text = Get-Content -Encoding UTF8 -Raw $history; break }
}
Write-Host "History: $text"
Get-ChildItem $meetings | ForEach-Object { Write-Host "$($_.Name) $($_.Length) bytes" }
Stop-Process -Id $hlas.Id -Force -ErrorAction SilentlyContinue
if (-not $text.ToLowerInvariant().Contains("zkouška")) { throw "The meeting did not reach History" }
if (@(Get-ChildItem $meetings -Filter "*.flac").Count -ne 1) { throw "Expected one recording" }

# Killed four seconds into the recording: the sound is on disk as an unfinished file.
Remove-Item $meetings -Recurse -Force
Start-Sleep -Seconds 1
$hlas = Start-Process -FilePath $Exe -PassThru
for ($i = 0; $i -lt 100 -and -not (Test-Path (Join-Path $meetings "*.part.flac")); $i++) { Start-Sleep -Milliseconds 100 }
Start-Sleep -Seconds 4
Stop-Process -Id $hlas.Id -Force
if (@(Get-ChildItem $meetings -Filter "*.part.flac").Count -ne 1) { throw "No unfinished recording on disk" }
Remove-Item Env:HLAS_SHOW
$hlas = Start-Process -FilePath $Exe -PassThru
Start-Sleep -Seconds 6
New-Item -ItemType Directory -Force -Path screenshots | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
[System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
$bmp.Save((Join-Path (Get-Location) "screenshots\meeting-recovered.png"))
Stop-Process -Id $hlas.Id -Force -ErrorAction SilentlyContinue
Get-ChildItem $meetings | ForEach-Object { Write-Host "$($_.Name) $($_.Length) bytes" }
Get-Content (Join-Path $data "debug.log") -Tail 40 -ErrorAction SilentlyContinue | Write-Host
if (@(Get-ChildItem $meetings -Filter "*.part*").Count -ne 0) { throw "The interrupted recording was not repaired" }
if (@(Get-ChildItem $meetings -Filter "*.flac").Count -ne 1) { throw "The interrupted recording is gone" }
Write-Host "OK: meeting recorded, transcribed and recovered on Windows"
