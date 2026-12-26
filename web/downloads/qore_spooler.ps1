param(
    [Parameter(Mandatory=$true)][string]$PrinterName,
    [Parameter(Mandatory=$true)][string]$PdfPath,
    [Parameter(Mandatory=$false)][string]$JobName = "QorePrint_Job",
    [Parameter(Mandatory=$false)][string]$OutputFile = ""
)

Add-Type -AssemblyName "System.Runtime.WindowsRuntime"
Add-Type -AssemblyName System.Drawing
[Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null

function Await-AsyncOp($asyncOp, $type) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -like 'IAsyncOperation*' } | Select-Object -First 1
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($asyncOp))
    if (-not $task.Wait(15000)) {
        throw "WinRT async operation timed out."
    }
    return $task.Result
}

function Await-AsyncAction($asyncAction) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -like 'IAsyncAction' } | Select-Object -First 1
    $task = $asTask.Invoke($null, @($asyncAction))
    if (-not $task.Wait(15000)) {
        throw "WinRT render action timed out."
    }
}

$script:bitmaps = @()
$script:streams = @()
$script:naturalWidths = @()
$script:pageIndex = 0
$script:currentY = 0
$script:slicesPrinted = 0
$script:maxTotalPages = 25
$script:lastBoundsW = 0
$script:lastBoundsH = 0
$script:lastPaperName = ""
$script:doc = $null
$script:sw = [System.Diagnostics.Stopwatch]::StartNew()

try {
    $fullPath = [System.IO.Path]::GetFullPath($PdfPath)
    if (-not (Test-Path -LiteralPath $fullPath)) {
        throw "PDF file not found: $fullPath"
    }

    $file = Await-AsyncOp ([Windows.Storage.StorageFile]::GetFileFromPathAsync($fullPath)) ([Windows.Storage.StorageFile])
    $pdfDoc = Await-AsyncOp ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])

    $pageLimit = [Math]::Min($pdfDoc.PageCount, $script:maxTotalPages)
    for ($i = 0; $i -lt $pageLimit; $i++) {
        $page = $pdfDoc.GetPage($i)
        $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
        $script:streams += $stream

        # WinRT page.Size is in DIPs (96 DPI). Keep crisp 3.0x sharpness,
        # capped safely so huge continuous receipts cannot trigger GDI OOM.
        $scaleFactor = 3.0
        $destW = [double]$page.Size.Width * $scaleFactor
        $destH = [double]$page.Size.Height * $scaleFactor
        if ($destW -gt 2048.0) {
            $ratio = 2048.0 / $destW
            $destW *= $ratio
            $destH *= $ratio
        }
        if ($destH -gt 8192.0) {
            $ratio = 8192.0 / $destH
            $destW *= $ratio
            $destH *= $ratio
        }

        $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
        $options.DestinationWidth = [uint32][Math]::Max(1, [Math]::Round($destW))
        $options.DestinationHeight = [uint32][Math]::Max(1, [Math]::Round($destH))

        Await-AsyncAction ($page.RenderToStreamAsync($stream, $options))
        $netStream = [System.IO.WindowsRuntimeStreamExtensions]::AsStream($stream)
        $bmp = New-Object System.Drawing.Bitmap($netStream)
        $script:bitmaps += $bmp
        # Natural page width in hundredths of an inch (for wide non-thermal printers like A4/Letter)
        $script:naturalWidths += ([double]$page.Size.Width / 96.0 * 100.0)
    }

    if ($script:bitmaps.Count -eq 0) {
        throw "PDF rendered 0 pages."
    }

    $script:doc = New-Object System.Drawing.Printing.PrintDocument
    $script:doc.PrinterSettings.PrinterName = $PrinterName
    if (-not $script:doc.PrinterSettings.IsValid) {
        throw "Printer '$PrinterName' is invalid or not installed."
    }
    $script:doc.DocumentName = $JobName
    $script:doc.OriginAtMargins = $false
    $script:doc.DefaultPageSettings.Margins = New-Object System.Drawing.Printing.Margins(0, 0, 0, 0)
    $script:doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController

    if (-not [string]::IsNullOrWhiteSpace($OutputFile)) {
        $script:doc.PrinterSettings.PrintToFile = $true
        $script:doc.PrinterSettings.PrintFileName = [System.IO.Path]::GetFullPath($OutputFile)
    }

    # For single-page tall receipts on narrow thermal printers (<= 4.5in / ~114mm),
    # try requesting an exact custom roll height so the receipt prints uncut.
    # If the driver ignores custom height (e.g. locks to 296.9mm / 210mm),
    # PrintPage automatically slices vertically so ZERO pixels are ever lost.
    $defaultW = [int]$script:doc.DefaultPageSettings.Bounds.Width
    $defaultH = [int]$script:doc.DefaultPageSettings.Bounds.Height
    $script:lastPaperName = [string]$script:doc.DefaultPageSettings.PaperSize.PaperName
    if ($script:bitmaps.Count -eq 1 -and $defaultW -gt 0 -and $defaultW -le 450) {
        $bmp0 = $script:bitmaps[0]
        $neededH = [int][Math]::Ceiling(($bmp0.Height * ($defaultW / [double]$bmp0.Width)) + 20)
        if ($neededH -gt $defaultH -and $neededH -le 12598) {
            try {
                $customPaper = New-Object System.Drawing.Printing.PaperSize("QoreReceipt", $defaultW, $neededH)
                $script:doc.DefaultPageSettings.PaperSize = $customPaper
                $script:lastPaperName = "QoreReceipt(${defaultW}x${neededH})"
            } catch {
                # Driver rejected custom size; automatic vertical slicing below handles it.
            }
        }
    }

    $script:pageIndex = 0
    $script:currentY = 0
    $script:slicesPrinted = 0

    $script:doc.add_PrintPage({
        param($sender, $e)
        if ($script:pageIndex -ge $script:bitmaps.Count -or $script:slicesPrinted -ge $script:maxTotalPages) {
            $e.HasMorePages = $false
            return
        }

        $bmp = $script:bitmaps[$script:pageIndex]
        $naturalW = $script:naturalWidths[$script:pageIndex]

        $hmX = [double]$e.PageSettings.HardMarginX
        $hmY = [double]$e.PageSettings.HardMarginY
        $boundsW = [double]$e.PageBounds.Width
        $boundsH = [double]$e.PageBounds.Height
        $script:lastBoundsW = [int][Math]::Round($boundsW)
        $script:lastBoundsH = [int][Math]::Round($boundsH)
        $script:lastPaperName = [string]$e.PageSettings.PaperSize.PaperName

        $availW = [Math]::Max(50.0, $boundsW - (2.0 * $hmX))
        $availH = [Math]::Max(50.0, $boundsH - (2.0 * $hmY))

        # On narrow thermal printers (<= 4.5in), fill full printable width.
        # On wide A4/Letter printers, preserve natural receipt width instead of zooming 3x.
        $printW = $availW
        if ($availW -gt 450.0 -and $naturalW -gt 50.0 -and $naturalW -lt $availW) {
            $printW = $naturalW
        }

        $scale = $printW / [double]$bmp.Width
        $maxSrcSlice = [int][Math]::Floor($availH / $scale)
        if ($maxSrcSlice -lt 1) {
            $maxSrcSlice = $bmp.Height
        }

        $remaining = $bmp.Height - $script:currentY
        $sliceSrcH = [int][Math]::Min($remaining, $maxSrcSlice)
        if ($sliceSrcH -lt 1) {
            $sliceSrcH = $remaining
        }

        $destH = [float]($sliceSrcH * $scale)
        $srcRect = New-Object System.Drawing.Rectangle(0, $script:currentY, $bmp.Width, $sliceSrcH)
        $destRect = New-Object System.Drawing.RectangleF([float]0.0, [float]0.0, [float]$printW, $destH)

        $e.Graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $e.Graphics.DrawImage($bmp, $destRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)

        $script:slicesPrinted++
        $script:currentY += $sliceSrcH
        if ($script:currentY -ge $bmp.Height) {
            $script:pageIndex++
            $script:currentY = 0
        }

        $e.HasMorePages = ($script:pageIndex -lt $script:bitmaps.Count -and $script:slicesPrinted -lt $script:maxTotalPages)
    })

    $script:doc.Print()
    $script:sw.Stop()
    $diag = [PSCustomObject]@{
        pdfPages = $pdfDoc.PageCount
        renderedPages = $script:bitmaps.Count
        slicesPrinted = $script:slicesPrinted
        paper = $script:lastPaperName
        bounds = @($script:lastBoundsW, $script:lastBoundsH)
        ms = $script:sw.ElapsedMilliseconds
    } | ConvertTo-Json -Compress
    Write-Output "PRINT_SUCCESS $diag"
    exit 0
} catch {
    Write-Error $_
    exit 1
} finally {
    if ($null -ne $script:doc) {
        try { $script:doc.Dispose() } catch {}
    }
    foreach ($bmp in $script:bitmaps) {
        try { if ($null -ne $bmp) { $bmp.Dispose() } } catch {}
    }
    foreach ($st in $script:streams) {
        try { if ($null -ne $st) { $st.Dispose() } } catch {}
    }
}
