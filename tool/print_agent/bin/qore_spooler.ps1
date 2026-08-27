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
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1
    $task = $asTask.Invoke($null, @($asyncAction))
    $task.Wait()
}

try {
    $fullPath = [System.IO.Path]::GetFullPath($PdfPath)
    $file = Await-AsyncOp ([Windows.Storage.StorageFile]::GetFileFromPathAsync($fullPath)) ([Windows.Storage.StorageFile])
    $pdfDoc = Await-AsyncOp ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
    
    $bitmaps = @()
    for ($i = 0; $i -lt $pdfDoc.PageCount; $i++) {
        $page = $pdfDoc.GetPage($i)
        $stream = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
        
        $options = New-Object Windows.Data.Pdf.PdfPageRenderOptions
        $options.DestinationWidth = [uint32]($page.Size.Width * 3.0)
        $options.DestinationHeight = [uint32]($page.Size.Height * 3.0)
        
        Await-AsyncAction ($page.RenderToStreamAsync($stream, $options))
        $netStream = [System.IO.WindowsRuntimeStreamExtensions]::AsStream($stream)
        $bmp = New-Object System.Drawing.Bitmap($netStream)
        $bitmaps += $bmp
    }
    
    $pageIndex = 0
    $doc = New-Object System.Drawing.Printing.PrintDocument
    $doc.PrinterSettings.PrinterName = $PrinterName
    $doc.DocumentName = $JobName
    $doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController # 100% silent, zero popups
    
    $doc.add_PrintPage({
        param($sender, $e)
        $currentBmp = $bitmaps[$pageIndex]
        
        # Calculate scaling to fit thermal printer printable width
        $printWidth = $e.PageBounds.Width
        $scale = $printWidth / $currentBmp.Width
        $printHeight = $currentBmp.Height * $scale
        
        $e.Graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $e.Graphics.DrawImage($currentBmp, 0, 0, $printWidth, $printHeight)
        
        $pageIndex++
        $e.HasMorePages = ($pageIndex -lt $bitmaps.Count)
    })
    
    $doc.Print()
    Write-Output "PRINT_SUCCESS"
    exit 0
} catch {
    Write-Error $_
    exit 1
}
