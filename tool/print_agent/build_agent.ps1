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

Write-Host "Syncing latest qore_spooler.ps1..." -ForegroundColor Cyan
$binSpooler = Join-Path $scriptDir "bin\qore_spooler.ps1"
$distSpooler = Join-Path $outputDir "qore_spooler.ps1"
$webSpooler = Join-Path $webDownloadDir "qore_spooler.ps1"
if (Test-Path $binSpooler) {
    Copy-Item -Path $binSpooler -Destination $distSpooler -Force
    Copy-Item -Path $binSpooler -Destination $webSpooler -Force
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
    $distBat = Join-Path $outputDir "Install-QoreHardware.bat"
    if (Test-Path $distBat) {
        Copy-Item -Path $distBat -Destination $installerBat -Force
    } elseif (Test-Path $installerBat) {
        Copy-Item -Path $installerBat -Destination $distBat -Force
    }

    # Package QoreHardware-Setup.zip for web downloads
    $zipPath = Join-Path $webDownloadDir "QoreHardware-Setup.zip"
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
    $spoolerPs1 = Join-Path $webDownloadDir "qore_spooler.ps1"
    $zipFiles = @($webDownloadExe, $installerBat)
    if (Test-Path $spoolerPs1) { $zipFiles += $spoolerPs1 }
    Compress-Archive -Path $zipFiles -DestinationPath $zipPath -Force

    # Also refresh QorePrint-Setup.zip spooler so legacy downloads never carry buggy script
    $qorePrintZip = Join-Path $webDownloadDir "QorePrint-Setup.zip"
    $qorePrintExe = Join-Path $webDownloadDir "QorePrint.exe"
    $qorePrintBat = Join-Path $webDownloadDir "Install-QorePrint.bat"
    if ((Test-Path $qorePrintExe) -and (Test-Path $qorePrintBat) -and (Test-Path $spoolerPs1)) {
        if (Test-Path $qorePrintZip) { Remove-Item $qorePrintZip -Force }
        Compress-Archive -Path @($qorePrintExe, $qorePrintBat, $spoolerPs1) -DestinationPath $qorePrintZip -Force
    }

    Write-Host "Copied to Web Downloads: $webDownloadExe" -ForegroundColor Green
    Write-Host "Packaged Setup Zip: $zipPath" -ForegroundColor Green
} else {
    Write-Host "Build Failed!" -ForegroundColor Red
    exit 1
}
