param(
    [string]$Root = '\\192.168.50.120\home\DSH-iOS',
    [int]$Keep = 2,
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
if ($Keep -lt 1) { throw 'Keep must be at least 1' }
if (-not (Test-Path -LiteralPath $Root)) { throw "NAS folder not found: $Root" }
$ipas = @(Get-ChildItem -LiteralPath $Root -Force -File -Filter 'DSHMobile-v*-unsigned.ipa' | Sort-Object {
    $versionText = $_.Name -replace '^DSHMobile-v', '' -replace '-unsigned\.ipa$', ''
    [version]$versionText
} -Descending)
Write-Output ("Found " + $ipas.Count + " versioned IPA(s); keeping newest " + $Keep + ".")
$keepNames = @($ipas | Select-Object -First $Keep | ForEach-Object { $_.Name })
foreach ($file in $ipas) {
    if ($keepNames -contains $file.Name) { Write-Output ("KEEP " + $file.Name); continue }
    $targets = @($file.FullName, (Join-Path $Root ($file.Name + '.sha256')))
    foreach ($target in $targets) {
        if (Test-Path -LiteralPath $target) {
            if ($WhatIf) { Write-Output ("WOULD REMOVE " + $target) }
            else { Remove-Item -LiteralPath $target -Force; Write-Output ("REMOVED " + $target) }
        }
    }
}
