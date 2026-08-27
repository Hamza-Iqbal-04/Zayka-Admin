# Build script for QorePrint Windows Agent
Write-Host "Building QorePrint Windows Agent..." -ForegroundColor Cyan

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$sourceFile = Join-Path $scriptDir "bin\qore_print_agent.dart"
$outputDir = Join-Path $scriptDir "dist"
$outputExe = Join-Path $outputDir "QorePrint.exe"
$webDownloadDir = Join-Path $scriptDir "..\..\web\downloads"
$webDownloadExe = Join-Path $webDownloadDir "QorePrint.exe"
$installerBat = Join-Path $webDownloadDir "Install-QorePrint.bat"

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
    $vbsContent = 'CreateObject("Wscript.Shell").Run """" & Replace(WScript.ScriptFullName, "run_silent.vbs", "QorePrint.exe") & """", 0, False'
    Set-Content -Path (Join-Path $outputDir "run_silent.vbs") -Value $vbsContent -Encoding ASCII
    Set-Content -Path (Join-Path $webDownloadDir "run_silent.vbs") -Value $vbsContent -Encoding ASCII

    Write-Host "Build Successful: $outputExe" -ForegroundColor Green
    Copy-Item -Path $outputExe -Destination $webDownloadExe -Force
    Copy-Item -Path $installerBat -Destination (Join-Path $outputDir "Install-QorePrint.bat") -Force
    Write-Host "Copied to Web Downloads: $webDownloadExe" -ForegroundColor Green
} else {
    Write-Host "Build Failed!" -ForegroundColor Red
}
