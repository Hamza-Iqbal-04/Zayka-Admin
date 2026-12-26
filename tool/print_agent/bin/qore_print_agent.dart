import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

const int kAgentPort = 18888;
const String kAgentVersion = '2.3.1';
const String kServiceName = 'QoreHardware';
const int kMaxPrintPayloadBytes = 10 * 1024 * 1024; // 10 MB safety cap
const Duration kSpoolerTimeout = Duration(seconds: 30);
const Duration kPrintDedupWindow = Duration(seconds: 10);
const Duration kPrinterCacheTtl = Duration(seconds: 8);
const int kMaxLogSizeBytes = 2 * 1024 * 1024; // 2 MB log rotation

int _printJobSeq = 0;
Future<void> _printQueueTail = Future<void>.value();
final Map<String, DateTime> _recentPrintSignatures = {};
List<Map<String, dynamic>> _cachedPrinterDetails = const [];
DateTime? _cachedPrinterDetailsAt;

void _log(String line) {
  try {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    final logDir = Directory(localAppData != null ? '$localAppData\\QoreHardware' : '.');
    if (!logDir.existsSync()) logDir.createSync(recursive: true);
    final logFile = File('${logDir.path}\\agent.log');
    if (logFile.existsSync()) {
      try {
        if (logFile.lengthSync() > kMaxLogSizeBytes) {
          final backup = File('${logDir.path}\\agent.log.old');
          if (backup.existsSync()) backup.deleteSync();
          logFile.renameSync(backup.path);
        }
      } catch (_) {}
    }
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

    _log('QoreHardware Agent v$kAgentVersion is active on port $kAgentPort (0.0.0.0 & 127.0.0.1)');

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

  // Add CORS + Private Network Access (PNA) headers for HTTPS Flutter Web
  response.headers.set('Access-Control-Allow-Origin', '*');
  response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  response.headers.set(
      'Access-Control-Allow-Headers',
      'Origin, X-Requested-With, Content-Type, Accept, Access-Control-Request-Private-Network');
  response.headers.set('Access-Control-Allow-Private-Network', 'true');
  response.headers.set('Access-Control-Max-Age', '86400');

  if (request.method == 'OPTIONS') {
    response.statusCode = HttpStatus.noContent;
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
        'multiPageSafe': true,
        'sliceSafe': true,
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
      if (body.length > kMaxPrintPayloadBytes * 2) {
        _sendJson(response, {
          'status': 'error',
          'message': 'Print payload exceeds maximum allowed size.',
        }, status: HttpStatus.requestEntityTooLarge);
        return;
      }

      Map<String, dynamic> jsonMap;
      try {
        jsonMap = jsonDecode(body) as Map<String, dynamic>;
      } catch (e) {
        _sendJson(response, {
          'status': 'error',
          'message': 'Invalid JSON payload: $e',
        }, status: HttpStatus.badRequest);
        return;
      }

      final printerName = (jsonMap['printer'] as String? ?? '').trim();
      final pdfBase64 = jsonMap['pdfBase64'] as String?;
      final jobName = (jsonMap['jobName'] as String? ?? 'QorePrint_Job').trim();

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

      Uint8List pdfBytes;
      try {
        pdfBytes = base64Decode(pdfBase64);
      } catch (e) {
        _sendJson(response, {
          'status': 'error',
          'message': 'Invalid base64 PDF data: $e',
        }, status: HttpStatus.badRequest);
        return;
      }

      if (pdfBytes.isEmpty || pdfBytes.length > kMaxPrintPayloadBytes) {
        _sendJson(response, {
          'status': 'error',
          'message': 'PDF size out of bounds (${pdfBytes.length} bytes).',
        }, status: HttpStatus.requestEntityTooLarge);
        return;
      }

      final printResult = await _enqueuePrintPdf(
        printerName: printerName,
        bytes: pdfBytes,
        jobName: jobName.isEmpty ? 'QorePrint_Job' : jobName,
      );

      if (printResult['success'] == true) {
        _sendJson(response, {
          'status': 'ok',
          'message': 'Printed successfully to $printerName',
          'jobName': jobName,
          ...printResult,
        });
      } else {
        _sendJson(response, {
          'status': 'error',
          'message': printResult['message'] ?? 'Failed to print job to $printerName',
          ...printResult,
        }, status: HttpStatus.internalServerError);
      }
      return;
    }

    if (request.method == 'POST' && path == '/open-cash-drawer') {
      final body = await utf8.decodeStream(request);
      final jsonMap = jsonDecode(body) as Map<String, dynamic>;
      final printerName = (jsonMap['printer'] as String? ?? '').trim();
      final hostOverride = (jsonMap['host'] as String? ?? '').trim();
      final tcpPortOverride = (jsonMap['tcpPort'] as num?)?.toInt();
      final pin = (jsonMap['pin'] as num?)?.toInt() ?? 0;
      final pulseBothPins = jsonMap['pulseBothPins'] == true;
      final pinByte = pin == 1 ? 0x01 : 0x00;

      if (printerName.isEmpty && hostOverride.isEmpty) {
        _sendJson(response, {'status': 'error', 'message': 'Missing printer'}, status: HttpStatus.badRequest);
        return;
      }

      final payload = _buildCashDrawerKickBytes(
        pinByte: pinByte,
        pulseBothPins: pulseBothPins,
      );
      final result = await _openCashDrawerRobust(
        printerName,
        payload,
        hostOverride: hostOverride.isEmpty ? null : hostOverride,
        tcpPortOverride: tcpPortOverride,
      );
      final success = result['success'] == true;
      _sendJson(
        response,
        {
          'status': success ? 'ok' : 'error',
          'method': result['method'],
          if (result['message'] != null) 'message': result['message'],
        },
        status: success ? HttpStatus.ok : HttpStatus.internalServerError,
      );
      return;
    }

    if (request.method == 'POST' && path == '/cash-drawer-status') {
      final body = await utf8.decodeStream(request);
      final jsonMap = body.trim().isEmpty
          ? <String, dynamic>{}
          : jsonDecode(body) as Map<String, dynamic>;
      final printerName = (jsonMap['printer'] as String? ?? '').trim();
      final hostOverride = (jsonMap['host'] as String? ?? '').trim();
      final tcpPortOverride = (jsonMap['tcpPort'] as num?)?.toInt();
      final baudRate = (jsonMap['baudRate'] as num?)?.toInt() ?? 9600;
      final invertLogic = jsonMap['invertLogic'] == true;
      final rawTimeout = (jsonMap['timeoutMs'] as num?)?.toInt() ?? 1200;
      final timeoutMs = rawTimeout.clamp(300, 4000);

      if (printerName.isEmpty && hostOverride.isEmpty) {
        _sendJson(
          response,
          {
            'status': 'ok',
            'supported': false,
            'transport': 'none',
            'reason': 'missing_printer',
            'message': 'No Receipt Printer configured.',
          },
        );
        return;
      }

      final result = await _queryCashDrawerStatus(
        printerName: printerName,
        hostOverride: hostOverride.isEmpty ? null : hostOverride,
        tcpPortOverride: tcpPortOverride,
        baudRate: baudRate,
        invertLogic: invertLogic,
        timeoutMs: timeoutMs,
      );
      _sendJson(response, {'status': 'ok', ...result});
      return;
    }

    if (request.method == 'GET' && path == '/serial-ports') {
      final ports = await _getWindowsSerialPorts();
      _sendJson(response, {
        'status': 'ok',
        'ports': ports,
      });
      return;
    }

    if (request.method == 'POST' && path == '/customer-display') {
      final body = await utf8.decodeStream(request);
      final jsonMap = jsonDecode(body) as Map<String, dynamic>;
      final port = (jsonMap['port'] as String? ?? '').trim().toUpperCase();
      final baudRate = (jsonMap['baudRate'] as num?)?.toInt() ?? 9600;
      final protocol = (jsonMap['protocol'] as String? ?? 'escpos').trim().toLowerCase();
      final line1 = (jsonMap['line1'] as String? ?? '');
      final line2 = (jsonMap['line2'] as String? ?? '');

      if (!RegExp(r'^COM\d{1,3}$').hasMatch(port)) {
        _sendJson(
          response,
          {'status': 'error', 'message': 'Invalid COM port "$port"'},
          status: HttpStatus.badRequest,
        );
        return;
      }

      final payload = _encodeVfdDisplayPayload(
        line1: line1,
        line2: line2,
        protocol: protocol,
      );
      final ok = _sendBytesToSerialPort(
        port: port,
        baudRate: baudRate,
        bytes: payload,
      );
      _sendJson(
        response,
        {
          'status': ok ? 'ok' : 'error',
          if (!ok) 'message': 'Failed to write to $port',
        },
        status: ok ? HttpStatus.ok : HttpStatus.internalServerError,
      );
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

Future<void> _sendJson(HttpResponse response, Map<String, dynamic> data, {int status = HttpStatus.ok}) async {
  try {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(data));
    await response.close();
  } catch (e) {
    _log('Notice: failed writing HTTP response: $e');
  }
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
      'oShell.Run "QoreHardware.exe", 0, False\r\n'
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

/// Get all installed Windows printers with real-time online/offline connection status (8s cache + 5s timeout)
Future<List<Map<String, dynamic>>> _getWindowsPrinterDetails() async {
  if (_cachedPrinterDetailsAt != null &&
      DateTime.now().difference(_cachedPrinterDetailsAt!) < kPrinterCacheTtl &&
      _cachedPrinterDetails.isNotEmpty) {
    return _cachedPrinterDetails;
  }

  final list = <Map<String, dynamic>>[];

  if (Platform.isWindows) {
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Get-CimInstance Win32_Printer | Select-Object Name, WorkOffline, PrinterStatus, PortName | ConvertTo-Json -Compress',
      ]).timeout(const Duration(seconds: 5));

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
        if (list.isNotEmpty) {
          _cachedPrinterDetails = list;
          _cachedPrinterDetailsAt = DateTime.now();
        }
      }
    } catch (e) {
      _log('Error querying Windows printer details: $e');
      if (_cachedPrinterDetails.isNotEmpty) {
        return _cachedPrinterDetails;
      }
    }
  }

  return list;
}

String _computePrintSignature(String printerName, String jobName, Uint8List bytes) {
  final sampleLen = bytes.length > 64 ? 64 : bytes.length;
  var hash = bytes.length;
  for (var i = 0; i < sampleLen; i++) {
    hash = ((hash * 31) + bytes[i]) & 0x7FFFFFFF;
  }
  if (bytes.length > 64) {
    for (var i = bytes.length - 64; i < bytes.length; i++) {
      hash = ((hash * 31) + bytes[i]) & 0x7FFFFFFF;
    }
  }
  return '${printerName.toLowerCase()}|$jobName|${bytes.length}|$hash';
}

/// Serializes all print jobs through a single FIFO queue and drops exact duplicate retries within 10s.
Future<Map<String, dynamic>> _enqueuePrintPdf({
  required String printerName,
  required Uint8List bytes,
  required String jobName,
}) {
  final now = DateTime.now();
  _recentPrintSignatures.removeWhere((_, ts) => now.difference(ts) > kPrintDedupWindow);
  final sig = _computePrintSignature(printerName, jobName, bytes);
  if (_recentPrintSignatures.containsKey(sig)) {
    _log('Deduplicated duplicate print request for $printerName ($jobName, ${bytes.length} bytes)');
    return Future.value({
      'success': true,
      'deduplicated': true,
      'exitCode': 0,
      'durationMs': 0,
    });
  }
  _recentPrintSignatures[sig] = now;

  final completer = Completer<Map<String, dynamic>>();
  _printQueueTail = _printQueueTail.catchError((_) {}).then((_) async {
    try {
      final result = await _printPdf(
        printerName: printerName,
        bytes: bytes,
        jobName: jobName,
      );
      if (result['success'] != true) {
        _recentPrintSignatures.remove(sig);
      }
      completer.complete(result);
    } catch (e) {
      _recentPrintSignatures.remove(sig);
      completer.complete({
        'success': false,
        'message': e.toString(),
      });
    }
  });
  return completer.future;
}

/// Print PDF silently to target printer with timeout and structured diagnostics
Future<Map<String, dynamic>> _printPdf({
  required String printerName,
  required Uint8List bytes,
  required String jobName,
}) async {
  final sw = Stopwatch()..start();
  final tempDir = Directory.systemTemp;
  final seq = ++_printJobSeq;
  final tempFile = File(
    '${tempDir.path}\\qore_print_${DateTime.now().microsecondsSinceEpoch}_$seq.pdf',
  );
  Process? proc;

  try {
    await tempFile.writeAsBytes(bytes, flush: true);

    if (!Platform.isWindows) {
      return {
        'success': false,
        'message': 'Direct spooler printing is only supported on Windows.',
      };
    }

    final spoolerScriptPath = _ensureSpoolerScript();

    proc = await Process.start('powershell', [
      '-NoProfile',
      '-NonInteractive',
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

    final stdoutFuture = utf8.decodeStream(proc.stdout);
    final stderrFuture = utf8.decodeStream(proc.stderr);
    int exitCode;
    try {
      exitCode = await proc.exitCode.timeout(kSpoolerTimeout);
    } on TimeoutException {
      _log('TIMEOUT: Spooler exceeded ${kSpoolerTimeout.inSeconds}s for $printerName ($jobName). Killing process.');
      proc.kill(ProcessSignal.sigkill);
      return {
        'success': false,
        'exitCode': -1,
        'durationMs': sw.elapsedMilliseconds,
        'message': 'Spooler timed out after ${kSpoolerTimeout.inSeconds}s.',
      };
    }

    final stdoutStr = (await stdoutFuture).trim();
    final stderrStr = (await stderrFuture).trim();
    sw.stop();

    _log('Spooler result for "$printerName" ($jobName, ${bytes.length}B): exitCode=$exitCode ms=${sw.elapsedMilliseconds} | stdout=$stdoutStr | stderr=$stderrStr');

    return {
      'success': exitCode == 0,
      'exitCode': exitCode,
      'durationMs': sw.elapsedMilliseconds,
      if (stdoutStr.isNotEmpty) 'diagnostics': stdoutStr,
      if (stderrStr.isNotEmpty && exitCode != 0) 'message': stderrStr,
    };
  } catch (e) {
    sw.stop();
    _log('Print error for "$printerName" ($jobName): $e');
    return {
      'success': false,
      'durationMs': sw.elapsedMilliseconds,
      'message': e.toString(),
    };
  } finally {
    try {
      if (tempFile.existsSync()) tempFile.deleteSync();
    } catch (_) {}
  }
}

/// Ensures the native Windows WinRT PDF GDI spooler script is extracted and always up to date
String _ensureSpoolerScript() {
  final appData = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
  final appDataDir = Directory('$appData\\QoreHardware');
  if (!appDataDir.existsSync()) {
    appDataDir.createSync(recursive: true);
  }
  final appDataScript = File('${appDataDir.path}\\qore_spooler.ps1');
  try {
    if (!appDataScript.existsSync() ||
        appDataScript.readAsStringSync() != _kSpoolerScriptContent) {
      appDataScript.writeAsStringSync(_kSpoolerScriptContent, flush: true);
      _log('Updated spooler script at ${appDataScript.path} for agent v$kAgentVersion');
    }
    return appDataScript.path;
  } catch (e) {
    _log('Notice: could not refresh AppData spooler script: $e');
  }

  final agentDir = File(Platform.resolvedExecutable).parent.path;
  final scriptFile = File('$agentDir\\qore_spooler.ps1');
  return scriptFile.path;
}

const String _kSpoolerScriptContent = r'''param(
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
''';

Uint8List _buildCashDrawerKickBytes({
  required int pinByte,
  bool pulseBothPins = false,
}) {
  // Include Real-Time Drawer Kick (DLE DC4 fn=1: 10 14 01 m t) BEFORE standard ESC p
  // so printers in Paper-End / buffered error states still fire the solenoid immediately.
  if (pulseBothPins) {
    return Uint8List.fromList([
      0x10, 0x14, 0x01, 0x00, 0x05,
      0x1B, 0x70, 0x00, 0x19, 0xFA,
      0x10, 0x14, 0x01, 0x01, 0x05,
      0x1B, 0x70, 0x01, 0x19, 0xFA,
    ]);
  }
  return Uint8List.fromList([
    0x10, 0x14, 0x01, pinByte, 0x05,
    0x1B, 0x70, pinByte, 0x19, 0xFA,
  ]);
}

final Map<String, ({DateTime cachedAt, Map<String, dynamic> info})>
    _printerPortCache = {};
const Duration _printerPortCacheTtl = Duration(seconds: 30);

Future<Map<String, dynamic>> _resolvePrinterPortInfo(String printerName) async {
  final cleanName = printerName.trim();
  if (cleanName.isEmpty || !Platform.isWindows) {
    return const {};
  }

  final cached = _printerPortCache[cleanName];
  if (cached != null &&
      DateTime.now().difference(cached.cachedAt) < _printerPortCacheTtl) {
    return cached.info;
  }

  try {
    final safePrinter = cleanName.replaceAll("'", "''");
    final res = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      "\$p = Get-CimInstance Win32_Printer -Filter \"Name='$safePrinter'\" | Select-Object -First 1 PortName; "
          "if (\$p) { \$port = \$p.PortName; \$tcp = Get-CimInstance Win32_TCPIPPrinterPort -Filter \"Name='\$port'\" -ErrorAction SilentlyContinue | Select-Object -First 1 HostAddress,PortNumber; "
          "@{ port = \$port; host = \$tcp.HostAddress; tcpPort = \$tcp.PortNumber } | ConvertTo-Json -Compress }",
    ]).timeout(const Duration(seconds: 3));

    if (res.exitCode == 0 && (res.stdout as String).trim().isNotEmpty) {
      final decoded = jsonDecode((res.stdout as String).trim());
      if (decoded is Map) {
        final resolvedPort = decoded['port']?.toString().trim();
        var resolvedHostIp = decoded['host']?.toString().trim();
        if ((resolvedHostIp == null || resolvedHostIp.isEmpty) &&
            resolvedPort != null &&
            resolvedPort.toUpperCase().startsWith('IP_')) {
          resolvedHostIp = resolvedPort.substring(3).trim();
        }
        final tcpPort = (decoded['tcpPort'] as num?)?.toInt() ?? 9100;
        final info = <String, dynamic>{
          if (resolvedPort != null && resolvedPort.isNotEmpty)
            'port': resolvedPort,
          if (resolvedHostIp != null && resolvedHostIp.isNotEmpty)
            'host': resolvedHostIp,
          'tcpPort': tcpPort > 0 ? tcpPort : 9100,
        };
        _printerPortCache[cleanName] = (cachedAt: DateTime.now(), info: info);
        return info;
      }
    }
  } catch (e) {
    _log('Port lookup failed for "$cleanName": $e');
  }
  return const {};
}

Map<String, dynamic> _parseDrawerStatusByte({
  required int statusByte,
  required String transport,
  required bool invertLogic,
}) {
  // ESC/POS DLE EOT 1 framing bits: bit 7=0, bit 4=1, bit 1=1, bit 0=0 -> (byte & 0x93) == 0x12
  if ((statusByte & 0x93) != 0x12) {
    return {
      'supported': false,
      'transport': transport,
      'rawByte': statusByte,
      'reason': 'invalid_status_byte',
      'message':
          'Printer responded with unrecognized status byte (0x${statusByte.toRadixString(16).toUpperCase().padLeft(2, '0')}). Using Software Reminder.',
    };
  }
  final pin3High = (statusByte & 0x04) != 0;
  final drawerOpen = invertLogic ? !pin3High : pin3High;
  return {
    'supported': true,
    'transport': transport,
    'drawerOpen': drawerOpen,
    'pin3High': pin3High,
    'rawByte': statusByte,
    'message': drawerOpen ? 'Drawer is open.' : 'Drawer is closed.',
  };
}

Future<Map<String, dynamic>> _queryCashDrawerStatus({
  required String printerName,
  String? hostOverride,
  int? tcpPortOverride,
  int baudRate = 9600,
  bool invertLogic = false,
  int timeoutMs = 1200,
}) async {
  // DLE EOT 1 (Transmit real-time printer status including DK pin 3)
  final query = Uint8List.fromList([0x10, 0x04, 0x01]);
  final timeout = Duration(milliseconds: timeoutMs);

  final portInfo = (hostOverride != null && hostOverride.isNotEmpty)
      ? <String, dynamic>{
          'host': hostOverride,
          'tcpPort': (tcpPortOverride != null && tcpPortOverride > 0)
              ? tcpPortOverride
              : 9100,
        }
      : await _resolvePrinterPortInfo(printerName);

  final resolvedPort = portInfo['port']?.toString().trim();
  final resolvedHost = portInfo['host']?.toString().trim();
  final resolvedTcpPort = (tcpPortOverride != null && tcpPortOverride > 0)
      ? tcpPortOverride
      : ((portInfo['tcpPort'] as num?)?.toInt() ?? 9100);

  // 1. Direct LAN/TCP:9100 bidirectional status check
  if (resolvedHost != null && resolvedHost.isNotEmpty) {
    Socket? socket;
    try {
      socket = await Socket.connect(
        resolvedHost,
        resolvedTcpPort,
        timeout: timeout,
      );
      final completer = Completer<int?>();
      final sub = socket.listen(
        (chunk) {
          if (chunk.isNotEmpty && !completer.isCompleted) {
            completer.complete(chunk.first);
          }
        },
        onError: (_) {
          if (!completer.isCompleted) completer.complete(null);
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete(null);
        },
        cancelOnError: true,
      );
      socket.add(query);
      await socket.flush();
      final statusByte = await completer.future.timeout(
        timeout,
        onTimeout: () => null,
      );
      await sub.cancel();
      if (statusByte == null) {
        return {
          'supported': false,
          'transport': 'tcp_direct',
          'reason': 'no_status_response',
          'message':
              'Printer at $resolvedHost:$resolvedTcpPort did not reply to ESC/POS status query. Using Software Reminder.',
        };
      }
      return _parseDrawerStatusByte(
        statusByte: statusByte,
        transport: 'tcp_direct',
        invertLogic: invertLogic,
      );
    } catch (e) {
      _log('TCP drawer status query failed ($resolvedHost:$resolvedTcpPort): $e');
      return {
        'supported': false,
        'transport': 'tcp_direct',
        'reason': 'tcp_unreachable',
        'message':
            'Could not reach printer at $resolvedHost:$resolvedTcpPort for sensor check.',
      };
    } finally {
      try {
        await socket?.close();
      } catch (_) {}
    }
  }

  // 2. Direct Serial/COM port bidirectional status check
  if (Platform.isWindows &&
      resolvedPort != null &&
      RegExp(r'^COM\d{1,3}:?$', caseSensitive: false).hasMatch(resolvedPort)) {
    final cleanPort = resolvedPort.replaceAll(':', '').toUpperCase();
    final statusByte = _queryByteFromSerialPort(
      port: cleanPort,
      baudRate: baudRate,
      requestBytes: query,
      timeoutMs: timeoutMs,
    );
    if (statusByte == null) {
      return {
        'supported': false,
        'transport': 'serial_com',
        'reason': 'no_status_response',
        'message':
            'Printer on $cleanPort did not reply to ESC/POS status query. Using Software Reminder.',
      };
    }
    return _parseDrawerStatusByte(
      statusByte: statusByte,
      transport: 'serial_com',
      invertLogic: invertLogic,
    );
  }

  // 3. USB / Windows spooler (write-only)
  return {
    'supported': false,
    'transport': 'winspool_usb',
    'reason': 'one_way_usb_spooler',
    'message':
        'USB Windows spooler is one-way and cannot read the drawer sensor. Using Software Reminder.',
  };
}

Future<Map<String, dynamic>> _openCashDrawerRobust(
  String printerName,
  Uint8List bytes, {
  String? hostOverride,
  int? tcpPortOverride,
}) async {
  // 1. Check if printer uses a network TCP/IP port (or explicit LAN IP override):
  //    direct TCP:9100 bypasses Windows spooler even when paper is out or queue is stuck.
  String? resolvedPort;
  String? resolvedHostIp;
  var resolvedTcpPort = (tcpPortOverride != null && tcpPortOverride > 0)
      ? tcpPortOverride
      : 9100;
  if (hostOverride != null && hostOverride.trim().isNotEmpty) {
    resolvedHostIp = hostOverride.trim();
  } else if (Platform.isWindows && printerName.trim().isNotEmpty) {
    final info = await _resolvePrinterPortInfo(printerName);
    resolvedPort = info['port']?.toString().trim();
    resolvedHostIp = info['host']?.toString().trim();
    final infoPort = (info['tcpPort'] as num?)?.toInt();
    if (infoPort != null && infoPort > 0 && tcpPortOverride == null) {
      resolvedTcpPort = infoPort;
    }
  }

  if (resolvedHostIp != null && resolvedHostIp.isNotEmpty) {
    try {
      final socket = await Socket.connect(
        resolvedHostIp,
        resolvedTcpPort,
        timeout: const Duration(seconds: 2),
      );
      socket.add(bytes);
      await socket.flush();
      await socket.close();
      _log('Cash drawer kicked directly via TCP $resolvedHostIp:$resolvedTcpPort');
      return {
        'success': true,
        'method': 'tcp_direct',
      };
    } catch (tcpErr) {
      _log('TCP drawer kick failed ($resolvedHostIp:$resolvedTcpPort): $tcpErr');
    }
  }

  // 2. Try standard winspool.drv RAW write (with un-pause safeguard)
  final spoolerOk = printerName.trim().isNotEmpty &&
      await _sendRawBytesToPrinter(printerName, bytes);
  if (spoolerOk) {
    return {
      'success': true,
      'method': 'winspool_raw',
    };
  }

  // 3. Fallback for serial/parallel local ports (COMx / LPTx) if spooler rejected
  if (Platform.isWindows &&
      resolvedPort != null &&
      RegExp(r'^(COM|LPT)\d+:?$', caseSensitive: false).hasMatch(resolvedPort)) {
    try {
      final cleanPort = resolvedPort.replaceAll(':', '').toUpperCase();
      final portFile = File(r'\\.\' + cleanPort);
      await portFile.writeAsBytes(bytes, flush: true);
      _log('Cash drawer kicked directly via local port $cleanPort');
      return {
        'success': true,
        'method': 'direct_port',
      };
    } catch (portErr) {
      _log('Direct port drawer fallback failed ($resolvedPort): $portErr');
    }
  }

  return {
    'success': false,
    'method': 'none',
    'message': 'Could not send drawer pulse to "$printerName". Check USB/RJ11 cable or printer power.',
  };
}

/// Direct Win32 FFI winspool.drv RAW write (zero PowerShell / csc.exe compile lag).
/// Opens the drawer in < 10ms on the very first attempt.
final class _DocInfo1W extends Struct {
  external Pointer<Uint16> pDocName;
  external Pointer<Uint16> pOutputFile;
  external Pointer<Uint16> pDataType;
}

typedef _OpenPrinterWNative = Int32 Function(
    Pointer<Uint16> pPrinterName, Pointer<IntPtr> phPrinter, Pointer<Void> pDefault);
typedef _OpenPrinterWDart = int Function(
    Pointer<Uint16> pPrinterName, Pointer<IntPtr> phPrinter, Pointer<Void> pDefault);

typedef _ClosePrinterNative = Int32 Function(IntPtr hPrinter);
typedef _ClosePrinterDart = int Function(int hPrinter);

typedef _StartDocPrinterWNative = Uint32 Function(
    IntPtr hPrinter, Uint32 level, Pointer<_DocInfo1W> pDocInfo);
typedef _StartDocPrinterWDart = int Function(
    int hPrinter, int level, Pointer<_DocInfo1W> pDocInfo);

typedef _EndDocPrinterNative = Int32 Function(IntPtr hPrinter);
typedef _EndDocPrinterDart = int Function(int hPrinter);

typedef _StartPagePrinterNative = Int32 Function(IntPtr hPrinter);
typedef _StartPagePrinterDart = int Function(int hPrinter);

typedef _EndPagePrinterNative = Int32 Function(IntPtr hPrinter);
typedef _EndPagePrinterDart = int Function(int hPrinter);

typedef _WritePrinterNative = Int32 Function(
    IntPtr hPrinter, Pointer<Uint8> pBuf, Uint32 cbBuf, Pointer<Uint32> pcWritten);
typedef _WritePrinterDart = int Function(
    int hPrinter, Pointer<Uint8> pBuf, int cbBuf, Pointer<Uint32> pcWritten);

Pointer<Uint16> _allocUtf16(
  int heap,
  _HeapAllocDart heapAlloc,
  String value,
) {
  final units = value.codeUnits;
  final ptr = heapAlloc(heap, 8, (units.length + 1) * 2).cast<Uint16>();
  for (var i = 0; i < units.length; i++) {
    ptr[i] = units[i];
  }
  ptr[units.length] = 0;
  return ptr;
}

bool _sendRawBytesViaWinSpoolFfi(String printerName, Uint8List bytes) {
  if (!Platform.isWindows || printerName.trim().isEmpty || bytes.isEmpty) {
    return false;
  }
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final winspool = DynamicLibrary.open('winspool.drv');
    final getProcessHeap = kernel32
        .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>('GetProcessHeap');
    final heapAlloc =
        kernel32.lookupFunction<_HeapAllocNative, _HeapAllocDart>('HeapAlloc');
    final heapFree =
        kernel32.lookupFunction<_HeapFreeNative, _HeapFreeDart>('HeapFree');

    final openPrinterW = winspool
        .lookupFunction<_OpenPrinterWNative, _OpenPrinterWDart>('OpenPrinterW');
    final closePrinter = winspool
        .lookupFunction<_ClosePrinterNative, _ClosePrinterDart>('ClosePrinter');
    final startDocPrinterW = winspool
        .lookupFunction<_StartDocPrinterWNative, _StartDocPrinterWDart>('StartDocPrinterW');
    final endDocPrinter = winspool
        .lookupFunction<_EndDocPrinterNative, _EndDocPrinterDart>('EndDocPrinter');
    final startPagePrinter = winspool
        .lookupFunction<_StartPagePrinterNative, _StartPagePrinterDart>('StartPagePrinter');
    final endPagePrinter = winspool
        .lookupFunction<_EndPagePrinterNative, _EndPagePrinterDart>('EndPagePrinter');
    final writePrinter = winspool
        .lookupFunction<_WritePrinterNative, _WritePrinterDart>('WritePrinter');

    final heap = getProcessHeap();
    final namePtr = _allocUtf16(heap, heapAlloc, printerName.trim());
    final docNamePtr = _allocUtf16(heap, heapAlloc, 'RAW_PULSE');
    final dataTypePtr = _allocUtf16(heap, heapAlloc, 'RAW');
    final handlePtr = heapAlloc(heap, 8, sizeOf<IntPtr>()).cast<IntPtr>();
    final docInfoPtr = heapAlloc(heap, 8, sizeOf<_DocInfo1W>()).cast<_DocInfo1W>();
    final dataPtr = heapAlloc(heap, 8, bytes.length).cast<Uint8>();
    final writtenPtr = heapAlloc(heap, 8, 4).cast<Uint32>();

    var hPrinter = 0;
    try {
      if (openPrinterW(namePtr, handlePtr, nullptr) == 0) {
        _log('FFI OpenPrinterW failed for "$printerName"');
        return false;
      }
      hPrinter = handlePtr.value;
      if (hPrinter == 0) return false;

      docInfoPtr.ref
        ..pDocName = docNamePtr
        ..pOutputFile = nullptr
        ..pDataType = dataTypePtr;

      final jobId = startDocPrinterW(hPrinter, 1, docInfoPtr);
      if (jobId == 0) {
        _log('FFI StartDocPrinterW failed for "$printerName"');
        return false;
      }
      try {
        if (startPagePrinter(hPrinter) == 0) {
          _log('FFI StartPagePrinter failed for "$printerName"');
          return false;
        }
        try {
          dataPtr.asTypedList(bytes.length).setAll(0, bytes);
          final ok = writePrinter(hPrinter, dataPtr, bytes.length, writtenPtr) != 0;
          final written = writtenPtr.value;
          _log('FFI RAW kick for "$printerName": ok=$ok written=$written/${bytes.length}');
          return ok && written == bytes.length;
        } finally {
          endPagePrinter(hPrinter);
        }
      } finally {
        endDocPrinter(hPrinter);
      }
    } finally {
      if (hPrinter != 0) {
        closePrinter(hPrinter);
      }
      heapFree(heap, 0, namePtr.cast());
      heapFree(heap, 0, docNamePtr.cast());
      heapFree(heap, 0, dataTypePtr.cast());
      heapFree(heap, 0, handlePtr.cast());
      heapFree(heap, 0, docInfoPtr.cast());
      heapFree(heap, 0, dataPtr.cast());
      heapFree(heap, 0, writtenPtr.cast());
    }
  } catch (e) {
    _log('FFI RAW kick exception for "$printerName": $e');
    return false;
  }
}

/// Send raw bytes (ESC/POS) directly to Windows printer spooler via winspool.drv
Future<bool> _sendRawBytesToPrinter(String printerName, Uint8List bytes) async {
  // Fast path: direct Win32 FFI (< 10ms, zero PowerShell/csc.exe compile lag)
  if (Platform.isWindows && _sendRawBytesViaWinSpoolFfi(printerName, bytes)) {
    return true;
  }

  final tempDir = Directory.systemTemp;
  final tempFile = File('${tempDir.path}\\qore_raw_${DateTime.now().millisecondsSinceEpoch}.bin');

  try {
    await tempFile.writeAsBytes(bytes, flush: true);

    if (!Platform.isWindows) return false;
    final rawScriptPath = _ensureRawSpoolerScript();
    final proc = await Process.start('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      rawScriptPath,
      '-PrinterName',
      printerName,
      '-FilePath',
      tempFile.path,
    ]);
    final stdoutFuture = utf8.decodeStream(proc.stdout);
    final stderrFuture = utf8.decodeStream(proc.stderr);
    int exitCode;
    try {
      exitCode = await proc.exitCode.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      _log('Raw print timeout for $printerName');
      return false;
    }
    final stdoutStr = (await stdoutFuture).trim();
    final stderrStr = (await stderrFuture).trim();
    _log('Raw print result for $printerName: exitCode=$exitCode | stdout=$stdoutStr | stderr=$stderrStr');
    return exitCode == 0;
  } catch (e) {
    print('Raw print error: $e');
    return false;
  } finally {
    try {
      if (tempFile.existsSync()) tempFile.deleteSync();
    } catch (_) {}
  }
}

String _ensureRawSpoolerScript() {
  final appData = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
  final appDataDir = Directory('$appData\\QoreHardware');
  if (!appDataDir.existsSync()) {
    appDataDir.createSync(recursive: true);
  }
  final scriptFile = File('${appDataDir.path}\\qore_raw_spooler.ps1');
  if (!scriptFile.existsSync() ||
      scriptFile.readAsStringSync() != _kRawSpoolerScriptContent) {
    scriptFile.writeAsStringSync(_kRawSpoolerScriptContent);
  }
  return scriptFile.path;
}

const String _kRawSpoolerScriptContent = r'''param(
    [Parameter(Mandatory=$true)][string]$PrinterName,
    [Parameter(Mandatory=$true)][string]$FilePath
)

$rawPrinterCode = @'
using System;
using System.IO;
using System.Runtime.InteropServices;

public class RawPrinterHelper {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    public class DOCINFOA {
        [MarshalAs(UnmanagedType.LPStr)] public string pDocName;
        [MarshalAs(UnmanagedType.LPStr)] public string pOutputFile;
        [MarshalAs(UnmanagedType.LPStr)] public string pDataType;
    }

    [DllImport("winspool.drv", EntryPoint = "OpenPrinterA", SetLastError = true, CharSet = CharSet.Ansi, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool OpenPrinter([MarshalAs(UnmanagedType.LPStr)] string szPrinter, out IntPtr hPrinter, IntPtr pd);

    [DllImport("winspool.drv", EntryPoint = "ClosePrinter", SetLastError = true, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool ClosePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", EntryPoint = "StartDocPrinterA", SetLastError = true, CharSet = CharSet.Ansi, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool StartDocPrinter(IntPtr hPrinter, int level, [In, MarshalAs(UnmanagedType.LPStruct)] DOCINFOA di);

    [DllImport("winspool.drv", EntryPoint = "EndDocPrinter", SetLastError = true, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool EndDocPrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", EntryPoint = "StartPagePrinter", SetLastError = true, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool StartPagePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", EntryPoint = "EndPagePrinter", SetLastError = true, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool EndPagePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", EntryPoint = "WritePrinter", SetLastError = true, ExactSpelling = true, CallingConvention = CallingConvention.StdCall)]
    public static extern bool WritePrinter(IntPtr hPrinter, IntPtr pBytes, int dwCount, out int dwWritten);

    public static bool SendFile(string printerName, string filePath) {
        if (!File.Exists(filePath)) return false;
        byte[] bytes = File.ReadAllBytes(filePath);
        IntPtr hPrinter = IntPtr.Zero;
        if (!OpenPrinter(printerName, out hPrinter, IntPtr.Zero)) return false;
        try {
            DOCINFOA di = new DOCINFOA();
            di.pDocName = "RAW_PULSE";
            di.pDataType = "RAW";
            if (!StartDocPrinter(hPrinter, 1, di)) return false;
            try {
                if (!StartPagePrinter(hPrinter)) return false;
                try {
                    IntPtr pUnmanagedBytes = Marshal.AllocCoTaskMem(bytes.Length);
                    Marshal.Copy(bytes, 0, pUnmanagedBytes, bytes.Length);
                    int dwWritten = 0;
                    bool success = WritePrinter(hPrinter, pUnmanagedBytes, bytes.Length, out dwWritten);
                    Marshal.FreeCoTaskMem(pUnmanagedBytes);
                    return success;
                } finally {
                    EndPagePrinter(hPrinter);
                }
            } finally {
                EndDocPrinter(hPrinter);
            }
        } finally {
            ClosePrinter(hPrinter);
        }
    }
}
'@

try {
    Add-Type -TypeDefinition $rawPrinterCode
} catch {
    # Type might already be added
}

$success = [RawPrinterHelper]::SendFile($PrinterName, $FilePath)
if ($success) {
    Write-Output "RAW_SUCCESS"
    exit 0
} else {
    Write-Error "RAW_FAILED"
    exit 1
}
''';

// ── 2-Line VFD Customer Pole Display (Windows COM/Serial) ──────────────────

Future<List<Map<String, String>>> _getWindowsSerialPorts() async {
  final results = <Map<String, String>>[];
  if (!Platform.isWindows) return results;

  try {
    const ps = r'''
$names = @{}
try {
  Get-CimInstance Win32_PnPEntity | Where-Object { $_.Name -match '\((COM\d+)\)' } | ForEach-Object {
    if ($_.Name -match '\((COM\d+)\)') {
      $names[$matches[1].ToUpper()] = $_.Name
    }
  }
} catch {}
$ports = [System.IO.Ports.SerialPort]::GetPortNames() | Sort-Object -Unique
$out = @()
foreach ($p in $ports) {
  $u = $p.ToUpper()
  $label = if ($names.ContainsKey($u)) { $names[$u] } else { $u }
  $out += @{ port = $u; label = $label }
}
if ($out.Count -eq 0) { '[]' } else { $out | ConvertTo-Json -Compress }
''';
    final res = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      ps,
    ]);
    if (res.exitCode == 0) {
      final rawText = (res.stdout as String).trim();
      if (rawText.isNotEmpty) {
        final decoded = jsonDecode(rawText);
        final list = decoded is List ? decoded : [decoded];
        for (final item in list) {
          if (item is Map) {
            final port = (item['port'] ?? '').toString().trim().toUpperCase();
            final label = (item['label'] ?? port).toString().trim();
            if (port.isNotEmpty) {
              results.add({'port': port, 'label': label});
            }
          }
        }
      }
    }
  } catch (e) {
    _log('Error querying serial ports: $e');
  }

  return results;
}

List<int> _sanitizeVfdLine(String text, {int width = 20}) {
  final codes = <int>[];
  for (final rune in text.runes) {
    if (codes.length >= width) break;
    if (rune >= 0x20 && rune <= 0x7E) {
      codes.add(rune);
    } else if (rune == 0x09) {
      codes.add(0x20);
    } else {
      codes.add(0x20);
    }
  }
  while (codes.length < width) {
    codes.add(0x20);
  }
  return codes;
}

Uint8List _encodeVfdDisplayPayload({
  required String line1,
  required String line2,
  required String protocol,
}) {
  final l1 = _sanitizeVfdLine(line1, width: 20);
  final l2 = _sanitizeVfdLine(line2, width: 20);

  if (protocol == 'cd5220') {
    return Uint8List.fromList([
      0x1B, 0x51, 0x41, ...l1, 0x0D,
      0x1B, 0x51, 0x42, ...l2, 0x0D,
    ]);
  }

  // Standard ESC/POS 20x2 VFD: Clear & Home (0x0C) + 40 ASCII chars
  return Uint8List.fromList([0x0C, ...l1, ...l2]);
}

final class _Dcb extends Struct {
  @Uint32()
  external int dcbLength;
  @Uint32()
  external int baudRate;
  @Uint32()
  external int flags;
  @Uint16()
  external int wReserved;
  @Uint16()
  external int xonLim;
  @Uint16()
  external int xoffLim;
  @Uint8()
  external int byteSize;
  @Uint8()
  external int parity;
  @Uint8()
  external int stopBits;
  @Int8()
  external int xonChar;
  @Int8()
  external int xoffChar;
  @Int8()
  external int errorChar;
  @Int8()
  external int eofChar;
  @Int8()
  external int evtChar;
  @Uint16()
  external int wReserved1;
}

final class _CommTimeouts extends Struct {
  @Uint32()
  external int readIntervalTimeout;
  @Uint32()
  external int readTotalTimeoutMultiplier;
  @Uint32()
  external int readTotalTimeoutConstant;
  @Uint32()
  external int writeTotalTimeoutMultiplier;
  @Uint32()
  external int writeTotalTimeoutConstant;
}

typedef _GetProcessHeapNative = IntPtr Function();
typedef _GetProcessHeapDart = int Function();

typedef _HeapAllocNative = Pointer<Void> Function(
    IntPtr hHeap, Uint32 dwFlags, IntPtr dwBytes);
typedef _HeapAllocDart = Pointer<Void> Function(
    int hHeap, int dwFlags, int dwBytes);

typedef _HeapFreeNative = Int32 Function(
    IntPtr hHeap, Uint32 dwFlags, Pointer<Void> lpMem);
typedef _HeapFreeDart = int Function(
    int hHeap, int dwFlags, Pointer<Void> lpMem);

typedef _CreateFileWNative = IntPtr Function(
  Pointer<Uint16> lpFileName,
  Uint32 dwDesiredAccess,
  Uint32 dwShareMode,
  Pointer<Void> lpSecurityAttributes,
  Uint32 dwCreationDisposition,
  Uint32 dwFlagsAndAttributes,
  IntPtr hTemplateFile,
);
typedef _CreateFileWDart = int Function(
  Pointer<Uint16> lpFileName,
  int dwDesiredAccess,
  int dwShareMode,
  Pointer<Void> lpSecurityAttributes,
  int dwCreationDisposition,
  int dwFlagsAndAttributes,
  int hTemplateFile,
);

typedef _GetCommStateNative = Int32 Function(IntPtr hFile, Pointer<_Dcb> lpDcb);
typedef _GetCommStateDart = int Function(int hFile, Pointer<_Dcb> lpDcb);

typedef _SetCommStateNative = Int32 Function(IntPtr hFile, Pointer<_Dcb> lpDcb);
typedef _SetCommStateDart = int Function(int hFile, Pointer<_Dcb> lpDcb);

typedef _SetCommTimeoutsNative = Int32 Function(
    IntPtr hFile, Pointer<_CommTimeouts> lpCommTimeouts);
typedef _SetCommTimeoutsDart = int Function(
    int hFile, Pointer<_CommTimeouts> lpCommTimeouts);

typedef _WriteFileNative = Int32 Function(
  IntPtr hFile,
  Pointer<Uint8> lpBuffer,
  Uint32 nNumberOfBytesToWrite,
  Pointer<Uint32> lpNumberOfBytesWritten,
  Pointer<Void> lpOverlapped,
);
typedef _WriteFileDart = int Function(
  int hFile,
  Pointer<Uint8> lpBuffer,
  int nNumberOfBytesToWrite,
  Pointer<Uint32> lpNumberOfBytesWritten,
  Pointer<Void> lpOverlapped,
);

typedef _ReadFileNative = Int32 Function(
  IntPtr hFile,
  Pointer<Uint8> lpBuffer,
  Uint32 nNumberOfBytesToRead,
  Pointer<Uint32> lpNumberOfBytesRead,
  Pointer<Void> lpOverlapped,
);
typedef _ReadFileDart = int Function(
  int hFile,
  Pointer<Uint8> lpBuffer,
  int nNumberOfBytesToRead,
  Pointer<Uint32> lpNumberOfBytesRead,
  Pointer<Void> lpOverlapped,
);

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

int? _queryByteFromSerialPort({
  required String port,
  required int baudRate,
  required Uint8List requestBytes,
  int timeoutMs = 800,
}) {
  if (!Platform.isWindows) return null;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final getProcessHeap = kernel32
        .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>('GetProcessHeap');
    final heapAlloc =
        kernel32.lookupFunction<_HeapAllocNative, _HeapAllocDart>('HeapAlloc');
    final heapFree =
        kernel32.lookupFunction<_HeapFreeNative, _HeapFreeDart>('HeapFree');
    final createFileW = kernel32
        .lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW');
    final getCommState = kernel32
        .lookupFunction<_GetCommStateNative, _GetCommStateDart>('GetCommState');
    final setCommState = kernel32
        .lookupFunction<_SetCommStateNative, _SetCommStateDart>('SetCommState');
    final setCommTimeouts =
        kernel32.lookupFunction<_SetCommTimeoutsNative, _SetCommTimeoutsDart>(
            'SetCommTimeouts');
    final writeFile =
        kernel32.lookupFunction<_WriteFileNative, _WriteFileDart>('WriteFile');
    final readFile =
        kernel32.lookupFunction<_ReadFileNative, _ReadFileDart>('ReadFile');
    final closeHandle = kernel32
        .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');

    final heap = getProcessHeap();
    final pathStr = r'\\.\' + port;
    final pathUnits = pathStr.codeUnits;
    final pathPtr = heapAlloc(heap, 8, (pathUnits.length + 1) * 2).cast<Uint16>();
    final dcbPtr = heapAlloc(heap, 8, sizeOf<_Dcb>()).cast<_Dcb>();
    final timeoutsPtr =
        heapAlloc(heap, 8, sizeOf<_CommTimeouts>()).cast<_CommTimeouts>();
    final writeBufPtr = heapAlloc(heap, 8, requestBytes.length).cast<Uint8>();
    final readBufPtr = heapAlloc(heap, 8, 1).cast<Uint8>();
    final writtenPtr = heapAlloc(heap, 8, 4).cast<Uint32>();
    final readPtr = heapAlloc(heap, 8, 4).cast<Uint32>();

    int handle = -1;
    try {
      for (int i = 0; i < pathUnits.length; i++) {
        pathPtr[i] = pathUnits[i];
      }
      pathPtr[pathUnits.length] = 0;

      handle = createFileW(pathPtr, 0xC0000000, 0, nullptr, 3, 0, 0);
      if (handle == -1 || handle == 0) {
        _log('Serial status open failed for $port (handle=$handle)');
        return null;
      }

      dcbPtr.ref.dcbLength = sizeOf<_Dcb>();
      if (getCommState(handle, dcbPtr) == 0) return null;
      dcbPtr.ref.baudRate = baudRate;
      dcbPtr.ref.byteSize = 8;
      dcbPtr.ref.parity = 0;
      dcbPtr.ref.stopBits = 0;
      dcbPtr.ref.flags = (dcbPtr.ref.flags | 0x0001) & ~0x0002;
      if (setCommState(handle, dcbPtr) == 0) return null;

      timeoutsPtr.ref
        ..readIntervalTimeout = 50
        ..readTotalTimeoutMultiplier = 10
        ..readTotalTimeoutConstant = timeoutMs.clamp(200, 3000)
        ..writeTotalTimeoutMultiplier = 10
        ..writeTotalTimeoutConstant = 500;
      setCommTimeouts(handle, timeoutsPtr);

      writeBufPtr.asTypedList(requestBytes.length).setAll(0, requestBytes);
      final writeOk = writeFile(
            handle,
            writeBufPtr,
            requestBytes.length,
            writtenPtr,
            nullptr,
          ) !=
          0;
      if (!writeOk || writtenPtr.value != requestBytes.length) return null;

      final readOk = readFile(handle, readBufPtr, 1, readPtr, nullptr) != 0;
      if (!readOk || readPtr.value < 1) return null;
      return readBufPtr.value;
    } finally {
      if (handle != -1 && handle != 0) {
        closeHandle(handle);
      }
      heapFree(heap, 0, pathPtr.cast());
      heapFree(heap, 0, dcbPtr.cast());
      heapFree(heap, 0, timeoutsPtr.cast());
      heapFree(heap, 0, writeBufPtr.cast());
      heapFree(heap, 0, readBufPtr.cast());
      heapFree(heap, 0, writtenPtr.cast());
      heapFree(heap, 0, readPtr.cast());
    }
  } catch (e) {
    _log('Serial status exception for $port: $e');
    return null;
  }
}

bool _sendBytesToSerialPort({
  required String port,
  required int baudRate,
  required Uint8List bytes,
}) {
  if (!Platform.isWindows) return false;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final getProcessHeap = kernel32
        .lookupFunction<_GetProcessHeapNative, _GetProcessHeapDart>('GetProcessHeap');
    final heapAlloc =
        kernel32.lookupFunction<_HeapAllocNative, _HeapAllocDart>('HeapAlloc');
    final heapFree =
        kernel32.lookupFunction<_HeapFreeNative, _HeapFreeDart>('HeapFree');
    final createFileW = kernel32
        .lookupFunction<_CreateFileWNative, _CreateFileWDart>('CreateFileW');
    final getCommState = kernel32
        .lookupFunction<_GetCommStateNative, _GetCommStateDart>('GetCommState');
    final setCommState = kernel32
        .lookupFunction<_SetCommStateNative, _SetCommStateDart>('SetCommState');
    final setCommTimeouts =
        kernel32.lookupFunction<_SetCommTimeoutsNative, _SetCommTimeoutsDart>(
            'SetCommTimeouts');
    final writeFile =
        kernel32.lookupFunction<_WriteFileNative, _WriteFileDart>('WriteFile');
    final closeHandle = kernel32
        .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');

    final heap = getProcessHeap();
    final pathStr = r'\\.\' + port;
    final pathUnits = pathStr.codeUnits;
    final pathPtr = heapAlloc(heap, 8, (pathUnits.length + 1) * 2).cast<Uint16>();
    final dcbPtr = heapAlloc(heap, 8, sizeOf<_Dcb>()).cast<_Dcb>();
    final timeoutsPtr =
        heapAlloc(heap, 8, sizeOf<_CommTimeouts>()).cast<_CommTimeouts>();
    final bufPtr = heapAlloc(heap, 8, bytes.length).cast<Uint8>();
    final writtenPtr = heapAlloc(heap, 8, 4).cast<Uint32>();

    int handle = -1;
    try {
      for (int i = 0; i < pathUnits.length; i++) {
        pathPtr[i] = pathUnits[i];
      }
      pathPtr[pathUnits.length] = 0;

      // GENERIC_READ | GENERIC_WRITE = 0xC0000000, OPEN_EXISTING = 3
      handle = createFileW(pathPtr, 0xC0000000, 0, nullptr, 3, 0, 0);
      if (handle == -1 || handle == 0) {
        _log('Serial open failed for $port (handle=$handle)');
        return false;
      }

      dcbPtr.ref.dcbLength = sizeOf<_Dcb>();
      if (getCommState(handle, dcbPtr) == 0) {
        _log('GetCommState failed for $port');
        return false;
      }
      dcbPtr.ref.baudRate = baudRate;
      dcbPtr.ref.byteSize = 8;
      dcbPtr.ref.parity = 0; // NOPARITY
      dcbPtr.ref.stopBits = 0; // ONESTOPBIT
      dcbPtr.ref.flags = (dcbPtr.ref.flags | 0x0001) & ~0x0002; // fBinary=1, fParity=0
      if (setCommState(handle, dcbPtr) == 0) {
        _log('SetCommState failed for $port');
        return false;
      }

      timeoutsPtr.ref
        ..readIntervalTimeout = 50
        ..readTotalTimeoutMultiplier = 10
        ..readTotalTimeoutConstant = 50
        ..writeTotalTimeoutMultiplier = 10
        ..writeTotalTimeoutConstant = 500;
      setCommTimeouts(handle, timeoutsPtr);

      bufPtr.asTypedList(bytes.length).setAll(0, bytes);
      final ok = writeFile(handle, bufPtr, bytes.length, writtenPtr, nullptr) != 0;
      return ok && writtenPtr.value == bytes.length;
    } finally {
      if (handle != -1 && handle != 0) {
        closeHandle(handle);
      }
      heapFree(heap, 0, pathPtr.cast());
      heapFree(heap, 0, dcbPtr.cast());
      heapFree(heap, 0, timeoutsPtr.cast());
      heapFree(heap, 0, bufPtr.cast());
      heapFree(heap, 0, writtenPtr.cast());
    }
  } catch (e) {
    _log('Serial write exception for $port: $e');
    return false;
  }
}
