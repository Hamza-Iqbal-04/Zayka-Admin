param(
    [Parameter(Mandatory=$true)][string]$PrinterName,
    [Parameter(Mandatory=$true)][string]$PdfPath,
    [Parameter(Mandatory=$false)][string]$JobName = "QorePrint_Job"
)

Add-Type -AssemblyName "System.Runtime.WindowsRuntime"
Add-Type -AssemblyName System.Drawing
[Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null

function Await-AsyncOp($asyncOp, $type) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -like 'IAsyncOperation*' } | Select-Object -First 1
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($asyncOp))
    $task.Wait()
    return $task.Result
}

function Await-AsyncAction($asyncAction) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -like 'IAsyncAction' } | Select-Object -First 1
    $task = $asTask.Invoke($null, @($asyncAction))
    $task.Wait()
}

$script:bitmaps = @()
$script:streams = @()
$script:pageIndex = 0
$script:maxPages = 25

try {
    $fullPath = [System.IO.Path]::GetFullPath($PdfPath)
    $file = Await-AsyncOp ([Windows.Storage.StorageFile]::GetFileFromPathAsync($fullPath)) ([Windows.Storage.StorageFile])
    $pdfDoc = Await-AsyncOp ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])

    $pageLimit = [Math]::Min($pdfDoc.PageCount, $script:maxPages)
    for ($i = 0; $i -lt $pageLimit; $i++) {
        $page = $pdfDoc.GetPage($i)
        $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
        $script:streams += $stream

        $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
        $options.DestinationWidth = [uint32]($page.Size.Width * 3.0)
        $options.DestinationHeight = [uint32]($page.Size.Height * 3.0)

        Await-AsyncAction ($page.RenderToStreamAsync($stream, $options))
        $netStream = [System.IO.WindowsRuntimeStreamExtensions]::AsStream($stream)
        $bmp = New-Object System.Drawing.Bitmap($netStream)
        $script:bitmaps += $bmp
    }

    if ($script:bitmaps.Count -eq 0) {
        throw "PDF rendered 0 pages."
    }

    $script:pageIndex = 0
    $doc = New-Object System.Drawing.Printing.PrintDocument
    $doc.PrinterSettings.PrinterName = $PrinterName
    $doc.DocumentName = $JobName
    $doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController # 100% silent, zero popups

    $doc.add_PrintPage({
        param($sender, $e)
        if ($script:pageIndex -ge $script:bitmaps.Count -or $script:pageIndex -ge $script:maxPages) {
            $e.HasMorePages = $false
            return
        }

        $currentBmp = $script:bitmaps[$script:pageIndex]

        # Calculate scaling to fit thermal printer printable width
        $printWidth = $e.PageBounds.Width
        $scale = $printWidth / $currentBmp.Width
        $printHeight = $currentBmp.Height * $scale

        $e.Graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $e.Graphics.DrawImage($currentBmp, 0, 0, $printWidth, $printHeight)

        $script:pageIndex++
        $e.HasMorePages = ($script:pageIndex -lt $script:bitmaps.Count -and $script:pageIndex -lt $script:maxPages)
    })

    $doc.Print()
    Write-Output "PRINT_SUCCESS"
    exit 0
} catch {
    Write-Error $_
    exit 1
} finally {
    foreach ($bmp in $script:bitmaps) {
        try { if ($null -ne $bmp) { $bmp.Dispose() } } catch {}
    }
    foreach ($st in $script:streams) {
        try { if ($null -ne $st) { $st.Dispose() } } catch {}
    }
}
