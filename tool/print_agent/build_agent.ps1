# Build script for QoreHardware Windows Agent
Write-Host "Building QoreHardware Windows Agent..." -ForegroundColor Cyan

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$sourceFile = Join-Path $scriptDir "bin\qore_print_agent.dart"
$outputDir = Join-Path $scriptDir "dist"
$outputExe = Join-Path $outputDir "QoreHardware.exe"
$webDownloadDir = Join-Path $scriptDir "..\..\web\downloads"
$webDownloadExe = Join-Path $webDownloadDir "QoreHardware.exe"
$installerBat = Join-Path $webDownloadDir "Install-QoreHardware.bat"

if (-not (Test-Path $outputDir)) {
    New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
}

if (-not (Test-Path $webDownloadDir)) {
    New-Item -ItemType Directory -Path $webDownloadDir -Force | Out-Null
}

Write-Host "Compiling Dart executable: $sourceFile -> $outputExe"
dart compile exe $sourceFile -o $outputExe

if ($LASTEXITCODE -eq 0) {
    # Generate run_silent.vbs in dist
    $vbsContent = 'CreateObject("Wscript.Shell").Run """" & Replace(WScript.ScriptFullName, "run_silent.vbs", "QoreHardware.exe") & """", 0, False'
    Set-Content -Path (Join-Path $outputDir "run_silent.vbs") -Value $vbsContent -Encoding ASCII
    Set-Content -Path (Join-Path $webDownloadDir "run_silent.vbs") -Value $vbsContent -Encoding ASCII

    Write-Host "Build Successful: $outputExe" -ForegroundColor Green
    Copy-Item -Path $outputExe -Destination $webDownloadExe -Force
    Copy-Item -Path $installerBat -Destination (Join-Path $outputDir "Install-QoreHardware.bat") -Force

    # Package QoreHardware-Setup.zip for web downloads
    $zipPath = Join-Path $webDownloadDir "QoreHardware-Setup.zip"
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
    $spoolerPs1 = Join-Path $webDownloadDir "qore_spooler.ps1"
    $zipFiles = @($webDownloadExe, $installerBat)
    if (Test-Path $spoolerPs1) { $zipFiles += $spoolerPs1 }
    Compress-Archive -Path $zipFiles -DestinationPath $zipPath -Force

    Write-Host "Copied to Web Downloads: $webDownloadExe" -ForegroundColor Green
    Write-Host "Packaged Setup Zip: $zipPath" -ForegroundColor Green
} else {
    Write-Host "Build Failed!" -ForegroundColor Red
}
