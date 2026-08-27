import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const int kAgentPort = 18888;
const String kAgentVersion = '1.0.0';
const String kServiceName = 'QorePrint';

void _log(String line) {
  try {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    final logDir = Directory(localAppData != null ? '$localAppData\\QorePrint' : '.');
    if (!logDir.existsSync()) logDir.createSync(recursive: true);
    final logFile = File('${logDir.path}\\agent.log');
    logFile.writeAsStringSync('[${DateTime.now().toIso8601String()}] $line\r\n', mode: FileMode.append);
  } catch (_) {}
}

Future<void> main(List<String> args) async {
  final completer = Completer<void>();

  runZonedGuarded(() async {
    // 1. Ensure auto-startup on Windows boot
    if (Platform.isWindows) {
      _ensureWindowsStartup();
    }

    // 2. Start HTTP server on port 18888 (accessible locally and on LAN for iPads/tablets)
    final server = await HttpServer.bind(
      InternetAddress.anyIPv4,
      kAgentPort,
      shared: true,
    );

    _log('QorePrint Agent v$kAgentVersion is active on port $kAgentPort (0.0.0.0 & 127.0.0.1)');

    server.listen(
      (HttpRequest request) {
        _handleRequest(request);
      },
      onError: (e, st) {
        _log('Server stream error: $e\n$st');
      },
      onDone: () {
        _log('Server closed');
        if (!completer.isCompleted) completer.complete();
      },
    );
  }, (error, stack) {
    _log('Uncaught daemon error: $error\n$stack');
  }, zoneSpecification: ZoneSpecification(
    print: (self, parent, zone, line) {
      _log(line);
    },
  ));

  await completer.future;
}

void _handleRequest(HttpRequest request) async {
  final response = request.response;

  // Add CORS headers for Flutter Web
  response.headers.set('Access-Control-Allow-Origin', '*');
  response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  response.headers.set('Access-Control-Allow-Headers', 'Origin, X-Requested-With, Content-Type, Accept');

  if (request.method == 'OPTIONS') {
    response.statusCode = HttpStatus.ok;
    await response.close();
    return;
  }

  final path = request.uri.path;

  try {
    if (request.method == 'GET' && (path == '/' || path == '/health' || path == '/status')) {
      _sendJson(response, {
        'status': 'ok',
        'service': kServiceName,
        'version': kAgentVersion,
        'platform': Platform.operatingSystem,
      });
      return;
    }

    if (request.method == 'GET' && path == '/printers') {
      final details = await _getWindowsPrinterDetails();
      final names = details.map((e) => e['name'] as String).toList();
      _sendJson(response, {
        'status': 'ok',
        'printers': names,
        'details': details,
      });
      return;
    }

    if (request.method == 'POST' && path == '/print') {
      final body = await utf8.decodeStream(request);
      final jsonMap = jsonDecode(body) as Map<String, dynamic>;

      final printerName = (jsonMap['printer'] as String? ?? '').trim();
      final pdfBase64 = jsonMap['pdfBase64'] as String?;
      final jobName = jsonMap['jobName'] as String? ?? 'QorePrint_Job';

      if (printerName.isEmpty) {
        _sendJson(response, {
          'status': 'error',
          'message': 'Missing "printer" name in request body',
        }, status: HttpStatus.badRequest);
        return;
      }

      if (pdfBase64 == null || pdfBase64.isEmpty) {
        _sendJson(response, {
          'status': 'error',
          'message': 'Missing "pdfBase64" data in request body',
        }, status: HttpStatus.badRequest);
        return;
      }

      final pdfBytes = base64Decode(pdfBase64);
      final success = await _printPdf(printerName: printerName, bytes: pdfBytes, jobName: jobName);

      if (success) {
        _sendJson(response, {
          'status': 'ok',
          'message': 'Printed successfully to $printerName',
          'jobName': jobName,
        });
      } else {
        _sendJson(response, {
          'status': 'error',
          'message': 'Failed to print job to $printerName',
        }, status: HttpStatus.internalServerError);
      }
      return;
    }

    if (request.method == 'POST' && path == '/open-cash-drawer') {
      final body = await utf8.decodeStream(request);
      final jsonMap = jsonDecode(body) as Map<String, dynamic>;
      final printerName = (jsonMap['printer'] as String? ?? '').trim();

      if (printerName.isEmpty) {
        _sendJson(response, {'status': 'error', 'message': 'Missing printer'}, status: HttpStatus.badRequest);
        return;
      }

      final success = await _sendRawBytesToPrinter(printerName, Uint8List.fromList([0x1B, 0x70, 0x00, 0x19, 0xFA]));
      _sendJson(response, {'status': success ? 'ok' : 'error'});
      return;
    }

    // Default 404
    _sendJson(response, {'status': 'error', 'message': 'Not Found'}, status: HttpStatus.notFound);
  } catch (e, st) {
    print('Error processing request: $e\n$st');
    _sendJson(response, {
      'status': 'error',
      'message': e.toString(),
    }, status: HttpStatus.internalServerError);
  }
}

void _sendJson(HttpResponse response, Map<String, dynamic> data, {int status = HttpStatus.ok}) {
  response.statusCode = status;
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(data));
  response.close();
}

/// Automatically register in Windows Startup registry so agent starts 100% invisibly in background on boot
void _ensureWindowsStartup() {
  try {
    final exePath = Platform.resolvedExecutable;
    if (exePath.toLowerCase().endsWith('dart.exe')) {
      // In development mode, don't register dart.exe
      return;
    }

    final exeFile = File(exePath);
    final vbsFile = File('${exeFile.parent.path}\\run_silent.vbs');

    // Create invisible launcher script (0 = SW_HIDE, zero console window)
    vbsFile.writeAsStringSync(
      'Set oShell = CreateObject("WScript.Shell")\r\n'
      'oShell.CurrentDirectory = "${exeFile.parent.path}"\r\n'
      'oShell.Run "QorePrint.exe", 0, False\r\n'
      'Set oShell = Nothing\r\n',
    );

    // Add to HKCU\Software\Microsoft\Windows\CurrentVersion\Run using wscript.exe
    Process.runSync('reg', [
      'add',
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
      '/v',
      kServiceName,
      '/t',
      'REG_SZ',
      '/d',
      'wscript.exe "${vbsFile.path}"',
      '/f',
    ]);
  } catch (e) {
    print('Notice: Could not register Windows startup: $e');
  }
}

/// Get all installed Windows printers with real-time online/offline connection status
Future<List<Map<String, dynamic>>> _getWindowsPrinterDetails() async {
  final list = <Map<String, dynamic>>[];

  if (Platform.isWindows) {
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Get-CimInstance Win32_Printer | Select-Object Name, WorkOffline, PrinterStatus, PortName | ConvertTo-Json -Compress',
      ]);

      if (result.exitCode == 0 && (result.stdout as String).trim().isNotEmpty) {
        final raw = jsonDecode((result.stdout as String).trim());
        final items = raw is List ? raw : [raw];
        for (final item in items) {
          if (item is Map) {
            final name = (item['Name'] ?? '').toString().trim();
            if (name.isEmpty) continue;
            final workOffline = item['WorkOffline'] == true;
            final printerStatus = (item['PrinterStatus'] as num?)?.toInt() ?? 3;
            final port = (item['PortName'] ?? '').toString().trim();

            // Printer is online if not marked as working offline, not disconnected, and not in error status (7 = offline, 2 = error)
            final isOnline = !workOffline && printerStatus != 7 && printerStatus != 2;

            list.add({
              'name': name,
              'isOnline': isOnline,
              'workOffline': workOffline,
              'printerStatus': printerStatus,
              'port': port,
            });
          }
        }
      }
    } catch (e) {
      _log('Error querying Windows printer details: $e');
    }
  }

  return list;
}

/// Print PDF silently to target printer
Future<bool> _printPdf({
  required String printerName,
  required Uint8List bytes,
  required String jobName,
}) async {
  final tempDir = Directory.systemTemp;
  final tempFile = File('${tempDir.path}\\qore_print_${DateTime.now().millisecondsSinceEpoch}.pdf');

  try {
    await tempFile.writeAsBytes(bytes, flush: true);

    if (Platform.isWindows) {
      final spoolerScriptPath = _ensureSpoolerScript();

      final result = await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        spoolerScriptPath,
        '-PrinterName',
        printerName,
        '-PdfPath',
        tempFile.path,
        '-JobName',
        jobName,
      ]);

      print('Native Windows Spooler result for $printerName ($jobName): exitCode=${result.exitCode} | stdout=${result.stdout} | stderr=${result.stderr}');
      return result.exitCode == 0;
    }

    return false;
  } catch (e) {
    print('Print error: $e');
    return false;
  } finally {
    Future.delayed(const Duration(seconds: 15), () {
      try {
        if (tempFile.existsSync()) tempFile.deleteSync();
      } catch (_) {}
    });
  }
}

/// Ensures the native Windows WinRT PDF GDI spooler script is extracted and available
String _ensureSpoolerScript() {
  final agentDir = File(Platform.resolvedExecutable).parent.path;
  final scriptFile = File('$agentDir\\qore_spooler.ps1');

  if (scriptFile.existsSync()) {
    return scriptFile.path;
  }

  // Also check AppData directory
  final appData = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
  final appDataDir = Directory('$appData\\QorePrint');
  if (!appDataDir.existsSync()) {
    appDataDir.createSync(recursive: true);
  }
  final appDataScript = File('${appDataDir.path}\\qore_spooler.ps1');
  if (!appDataScript.existsSync()) {
    appDataScript.writeAsStringSync(_kSpoolerScriptContent);
  }
  return appDataScript.path;
}

const String _kSpoolerScriptContent = r'''param(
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
    $doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController
    
    $doc.add_PrintPage({
        param($sender, $e)
        $currentBmp = $bitmaps[$pageIndex]
        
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
''';

/// Send raw bytes (ESC/POS) directly to Windows printer port/spooler
Future<bool> _sendRawBytesToPrinter(String printerName, Uint8List bytes) async {
  final tempDir = Directory.systemTemp;
  final tempFile = File('${tempDir.path}\\qore_raw_${DateTime.now().millisecondsSinceEpoch}.bin');

  try {
    await tempFile.writeAsBytes(bytes, flush: true);

    if (Platform.isWindows) {
      final psScript = '''
\$printer = "$printerName"
\$file = "${tempFile.path.replaceAll('\\', '\\\\')}"
[System.IO.File]::Copy(\$file, "\\\\localhost\\\\\$printer", \$true)
''';

      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        psScript,
      ]);

      return result.exitCode == 0;
    }

    return false;
  } catch (e) {
    print('Raw print error: $e');
    return false;
  } finally {
    Future.delayed(const Duration(seconds: 2), () {
      try {
        if (tempFile.existsSync()) tempFile.deleteSync();
      } catch (_) {}
    });
  }
}
