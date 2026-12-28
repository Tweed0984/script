
$u="https://raw.githubusercontent.com/Tweed0984/script/main/Windows-Network-Mode-Switcher.ps1"
$f="$env:TEMP\Windows-Network-Mode-Switcher.ps1"
$b=[Net.WebClient]::new().DownloadData($u)
if($b.Length -lt 3 -or $b[0] -ne 239 -or $b[1] -ne 187 -or $b[2] -ne 191){throw "Invalid UTF-8 BOM"}
[IO.File]::WriteAllBytes($f,$b)
Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -NoExit -ExecutionPolicy Bypass -File `"$f`""
