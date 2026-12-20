import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

const int kAgentPort = 18888;
const String kAgentVersion = '2.1.0';
const String kServiceName = 'QoreHardware';

void _log(String line) {
  try {
    final localAppData = Platform.environment['LOCALAPPDATA'];
    final logDir = Directory(localAppData != null ? '$localAppData\\QoreHardware' : '.');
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
      final pin = (jsonMap['pin'] as num?)?.toInt() ?? 0;
      final pulseBothPins = jsonMap['pulseBothPins'] == true;
      final pinByte = pin == 1 ? 0x01 : 0x00;

      if (printerName.isEmpty) {
        _sendJson(response, {'status': 'error', 'message': 'Missing printer'}, status: HttpStatus.badRequest);
        return;
      }

      final payload = _buildCashDrawerKickBytes(
        pinByte: pinByte,
        pulseBothPins: pulseBothPins,
      );
      final result = await _openCashDrawerRobust(printerName, payload);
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
  final appDataDir = Directory('$appData\\QoreHardware');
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

Future<Map<String, dynamic>> _openCashDrawerRobust(
  String printerName,
  Uint8List bytes,
) async {
  // 1. Check if printer uses a network TCP/IP port: direct TCP:9100 bypasses Windows spooler
  //    completely even when paper is out or an old receipt job is stuck in queue.
  String? resolvedPort;
  String? resolvedHostIp;
  if (Platform.isWindows) {
    try {
      final safePrinter = printerName.replaceAll("'", "''");
      final res = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "\$p = Get-CimInstance Win32_Printer -Filter \"Name='$safePrinter'\" | Select-Object -First 1 PortName; "
            "if (\$p) { \$port = \$p.PortName; \$tcp = Get-CimInstance Win32_TCPIPPrinterPort -Filter \"Name='\$port'\" -ErrorAction SilentlyContinue | Select-Object -First 1 HostAddress,PortNumber; "
            "@{ port = \$port; host = \$tcp.HostAddress; tcpPort = \$tcp.PortNumber } | ConvertTo-Json -Compress }",
      ]).timeout(const Duration(seconds: 3));
      if (res.exitCode == 0 && (res.stdout as String).trim().isNotEmpty) {
        final info = jsonDecode((res.stdout as String).trim());
        if (info is Map) {
          resolvedPort = info['port']?.toString().trim();
          resolvedHostIp = info['host']?.toString().trim();
          if ((resolvedHostIp == null || resolvedHostIp.isEmpty) &&
              resolvedPort != null &&
              resolvedPort.toUpperCase().startsWith('IP_')) {
            resolvedHostIp = resolvedPort.substring(3).trim();
          }
          final tcpPort = (info['tcpPort'] as num?)?.toInt() ?? 9100;
          if (resolvedHostIp != null && resolvedHostIp.isNotEmpty) {
            try {
              final socket = await Socket.connect(
                resolvedHostIp,
                tcpPort > 0 ? tcpPort : 9100,
                timeout: const Duration(seconds: 2),
              );
              socket.add(bytes);
              await socket.flush();
              await socket.close();
              _log('Cash drawer kicked directly via TCP $resolvedHostIp:$tcpPort');
              return {
                'success': true,
                'method': 'tcp_direct',
              };
            } catch (tcpErr) {
              _log('TCP drawer kick failed ($resolvedHostIp:$tcpPort): $tcpErr');
            }
          }
        }
      }
    } catch (e) {
      _log('Port lookup before drawer kick failed: $e');
    }
  }

  // 2. Try standard winspool.drv RAW write (with un-pause safeguard)
  final spoolerOk = await _sendRawBytesToPrinter(printerName, bytes);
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

/// Send raw bytes (ESC/POS) directly to Windows printer spooler via winspool.drv
Future<bool> _sendRawBytesToPrinter(String printerName, Uint8List bytes) async {
  final tempDir = Directory.systemTemp;
  final tempFile = File('${tempDir.path}\\qore_raw_${DateTime.now().millisecondsSinceEpoch}.bin');

  try {
    await tempFile.writeAsBytes(bytes, flush: true);

    if (Platform.isWindows) {
      final rawScriptPath = _ensureRawSpoolerScript();
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        rawScriptPath,
        '-PrinterName',
        printerName,
        '-FilePath',
        tempFile.path,
      ]);

      _log('Raw print result for $printerName: exitCode=${result.exitCode} | stdout=${result.stdout} | stderr=${result.stderr}');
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

typedef _CloseHandleNative = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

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
