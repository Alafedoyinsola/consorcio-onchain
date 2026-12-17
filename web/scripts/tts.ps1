# Offline text-to-speech with the built-in Windows voice. Reads {"key": "text", ...} JSON, writes <key>.wav files.
param([Parameter(Mandatory)][string]$In, [Parameter(Mandatory)][string]$OutDir, [string]$Voice = 'Microsoft Zira Desktop', [int]$Rate = 0)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$lines = Get-Content $In -Raw -Encoding UTF8 | ConvertFrom-Json
New-Item -ItemType Directory -Force $OutDir | Out-Null
$s = New-Object System.Speech.Synthesis.SpeechSynthesizer
$s.SelectVoice($Voice)
$s.Rate = $Rate
foreach ($p in $lines.PSObject.Properties) {
  $fmt = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo 24000, ([System.Speech.AudioFormat.AudioBitsPerSample]::Sixteen), ([System.Speech.AudioFormat.AudioChannel]::Mono)
  $s.SetOutputToWaveFile((Join-Path $OutDir "$($p.Name).wav"), $fmt)
  $s.Speak([string]$p.Value)
}
$s.SetOutputToNull()
$s.Dispose()
