import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/BranchFilterService.dart';
import '../../main.dart';
import '../core/critical_modal_service.dart';
import 'export_report_service.dart';

final GlobalKey<ScaffoldMessengerState> reportExportMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

enum ReportExportJobStatus {
  queued,
  running,
  completed,
  failed,
}

enum ReportExportDownloadStatus {
  notReady,
  ready,
  downloading,
  failed,
  downloaded,
}

class ReportExportRequest {
  final DateTimeRange dateRange;
  final String format;
  final Set<String> selectedSections;
  final List<String> branchIds;
  final BranchFilterService branchFilter;
  final UserScopeService userScope;
  final String orderTypeFilter;
  final String statusFilter;
  final int selectedReportCount;

  const ReportExportRequest({
    required this.dateRange,
    required this.format,
    required this.selectedSections,
    required this.branchIds,
    required this.branchFilter,
    required this.userScope,
    required this.orderTypeFilter,
    required this.statusFilter,
    required this.selectedReportCount,
  });

  String get signature {
    final sections = selectedSections.toList()..sort();
    final branches = branchIds.toList()..sort();
    return [
      format.trim().toLowerCase(),
      dateRange.start.toIso8601String(),
      dateRange.end.toIso8601String(),
      sections.join(','),
      branches.join(','),
      orderTypeFilter,
      statusFilter,
    ].join('|');
  }
}

class ReportExportJob {
  final String id;
  final ReportExportRequest request;
  final DateTime createdAt;
  ReportExportJobStatus status;
  String progressLabel;
  String? errorMessage;
  String? downloadErrorMessage;
  bool minimized;
  bool readyPopupShown;
  bool readyPopupPending;
  DateTime? completedAt;
  ExportReportArtifact? artifact;
  ReportExportDownloadStatus downloadStatus;

  ReportExportJob({
    required this.id,
    required this.request,
    required this.createdAt,
    this.status = ReportExportJobStatus.queued,
    this.progressLabel = 'Queued...',
    this.errorMessage,
    this.downloadErrorMessage,
    this.minimized = false,
    this.readyPopupShown = false,
    this.readyPopupPending = false,
    this.completedAt,
    this.artifact,
    this.downloadStatus = ReportExportDownloadStatus.notReady,
  });

  bool get isActive =>
      status == ReportExportJobStatus.queued ||
      status == ReportExportJobStatus.running;

  bool get isCompleted => status == ReportExportJobStatus.completed;

  bool get isFailed => status == ReportExportJobStatus.failed;
}

class ReportExportQueueService extends ChangeNotifier {
  static const int _maxStoredJobs = 4;
  static const Duration _maxStoredAge = Duration(minutes: 30);
  static const Duration _longRunningHintDelay = Duration(seconds: 4);

  final Map<String, ReportExportJob> _jobs = {};
  final Map<String, String> _jobIdBySignature = {};
  final Map<String, Timer> _longRunningTimers = {};

  List<ReportExportJob> get jobs {
    final values = _jobs.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(values);
  }

  ReportExportJob? job(String id) => _jobs[id];

  ReportExportJob? activeJobForSignature(String signature) {
    final id = _jobIdBySignature[signature];
    final job = id == null ? null : _jobs[id];
    return job != null && job.isActive ? job : null;
  }

  ReportExportJob startExport(ReportExportRequest request) {
    cleanupCompletedJobs();
    final existing = activeJobForSignature(request.signature);
    if (existing != null) return existing;

    final id = 'local_report_${DateTime.now().millisecondsSinceEpoch}';
    final job = ReportExportJob(
      id: id,
      request: request,
      createdAt: DateTime.now(),
      status: ReportExportJobStatus.queued,
      progressLabel: 'Queued for local export...',
    );
    _jobs[id] = job;
    _jobIdBySignature[request.signature] = id;
    notifyListeners();
    unawaited(_run(job));
    return job;
  }

  void minimize(String jobId) {
    final job = _jobs[jobId];
    if (job == null) return;
    job.minimized = true;
    notifyListeners();
  }

  Future<void> retry(String jobId) async {
    final job = _jobs[jobId];
    if (job == null || job.isActive) return;
    job
      ..status = ReportExportJobStatus.queued
      ..progressLabel = 'Queued for local export...'
      ..errorMessage = null
      ..downloadErrorMessage = null
      ..artifact = null
      ..completedAt = null;
    job.downloadStatus = ReportExportDownloadStatus.notReady;
    job.readyPopupShown = false;
    job.readyPopupPending = false;
    _jobIdBySignature[job.request.signature] = job.id;
    notifyListeners();
    await _run(job);
  }

  void dismiss(String jobId) {
    final job = _jobs.remove(jobId);
    if (job == null) return;
    _jobIdBySignature.remove(job.request.signature);
    _longRunningTimers.remove(jobId)?.cancel();
    notifyListeners();
  }

  Future<void> download(String jobId) async {
    final job = _jobs[jobId];
    final artifact = job?.artifact;
    if (job == null || artifact == null) return;
    if (job.downloadStatus == ReportExportDownloadStatus.downloading) return;
    job.downloadStatus = ReportExportDownloadStatus.downloading;
    job.downloadErrorMessage = null;
    notifyListeners();
    try {
      await artifact.save();
      job.downloadStatus = ReportExportDownloadStatus.downloaded;
      job.downloadErrorMessage = null;
      notifyListeners();
      cleanupCompletedJobs();
    } catch (error) {
      job.downloadStatus = ReportExportDownloadStatus.failed;
      job.downloadErrorMessage =
          'Report is ready, but the browser could not start the download. Try Download again.';
      debugPrint('Report export download failed: $error');
      notifyListeners();
      _showDownloadFailedSnackBar(job);
    }
  }

  void clearDownloaded(String jobId) {
    final job = _jobs[jobId];
    if (job == null) return;
    if (job.downloadStatus == ReportExportDownloadStatus.downloaded ||
        job.isCompleted ||
        job.isFailed) {
      dismiss(jobId);
    }
  }

  void cleanupCompletedJobs({
    Duration maxAge = _maxStoredAge,
    int maxCount = _maxStoredJobs,
  }) {
    final now = DateTime.now();
    final removable = _jobs.values
        .where((job) => !job.isActive)
        .where((job) {
          final completedAt = job.completedAt ?? job.createdAt;
          return now.difference(completedAt) > maxAge;
        })
        .map((job) => job.id)
        .toList();

    final finished = _jobs.values.where((job) => !job.isActive).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (finished.length > maxCount) {
      removable.addAll(finished.skip(maxCount).map((job) => job.id));
    }

    if (removable.isEmpty) return;
    for (final id in removable.toSet()) {
      final job = _jobs.remove(id);
      if (job == null) continue;
      _jobIdBySignature.remove(job.request.signature);
      _longRunningTimers.remove(id)?.cancel();
    }
    notifyListeners();
  }

  Future<void> _run(ReportExportJob job) async {
    job
      ..status = ReportExportJobStatus.running
      ..progressLabel = 'Preparing report locally...'
      ..errorMessage = null;
    notifyListeners();

    _longRunningTimers[job.id]?.cancel();
    _longRunningTimers[job.id] = Timer(_longRunningHintDelay, () {
      final current = _jobs[job.id];
      if (current == null || !current.isActive) return;
      current.progressLabel =
          'Still preparing locally. You can minimize this and keep working. Keep this app tab open until it finishes.';
      notifyListeners();
    });

    try {
      final artifact = await ExportReportService.generateArtifact(
        dateRange: job.request.dateRange,
        format: job.request.format,
        selectedSections: job.request.selectedSections,
        branchIds: job.request.branchIds,
        branchFilter: job.request.branchFilter,
        userScope: job.request.userScope,
        orderTypeFilter: job.request.orderTypeFilter,
        statusFilter: job.request.statusFilter,
      );
      _longRunningTimers.remove(job.id)?.cancel();
      job
        ..status = ReportExportJobStatus.completed
        ..progressLabel = 'Report ready.'
        ..artifact = artifact
        ..completedAt = DateTime.now()
        ..errorMessage = null;
      job.downloadStatus = ReportExportDownloadStatus.ready;
      job.downloadErrorMessage = null;
      notifyListeners();
      showReadyPopup(job.id);
      cleanupCompletedJobs();
    } catch (error, stackTrace) {
      _longRunningTimers.remove(job.id)?.cancel();
      job
        ..status = ReportExportJobStatus.failed
        ..progressLabel = 'Report failed.'
        ..errorMessage = _friendlyError(error);
      job.downloadStatus = ReportExportDownloadStatus.notReady;
      debugPrint('Report export failed: $error\n$stackTrace');
      notifyListeners();
    }
  }

  void showReadyPopup(String jobId) {
    final job = _jobs[jobId];
    if (job == null || !job.isCompleted || job.artifact == null) return;
    if (job.readyPopupShown) return;

    final context = reportExportMessengerKey.currentContext;
    if (context == null) {
      job.readyPopupShown = true;
      notifyListeners();
      _showReadySnackBar(job);
      return;
    }

    CriticalModalService? criticalModalService;
    try {
      criticalModalService =
          Provider.of<CriticalModalService>(context, listen: false);
    } catch (_) {
      criticalModalService = null;
    }

    if (criticalModalService?.blocksOperationalPopups == true) {
      if (job.readyPopupPending) return;
      job.readyPopupPending = true;
      notifyListeners();
      criticalModalService!.runAfterUnblocked(() => showReadyPopup(jobId));
      return;
    }

    job.readyPopupShown = true;
    job.readyPopupPending = false;
    notifyListeners();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final dialogContext = reportExportMessengerKey.currentContext;
      if (dialogContext == null) {
        _showReadySnackBar(job);
        return;
      }
      try {
        unawaited(
          showDialog<void>(
            context: dialogContext,
            barrierDismissible: true,
            builder: (context) => AlertDialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
              title: Row(
                children: [
                  const Icon(Icons.check_circle_rounded, color: Colors.green),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Report is ready',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.artifact?.fileName ?? 'Business report',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Generated ${_formatTime(job.completedAt ?? DateTime.now())}. Download it before closing or refreshing this app tab.',
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Dismiss'),
                ),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    unawaited(download(job.id));
                  },
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Download'),
                ),
              ],
            ),
          ),
        );
      } catch (error) {
        debugPrint('Report ready popup failed: $error');
        _showReadySnackBar(job);
      }
    });
  }

  void _showReadySnackBar(ReportExportJob job) {
    final messenger = reportExportMessengerKey.currentState;
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 12),
          content: Text(
            '${job.artifact?.fileName ?? 'Report'} is ready. Download before closing this app tab.',
          ),
          action: SnackBarAction(
            label: 'Download',
            onPressed: () => unawaited(download(job.id)),
          ),
        ),
      );
  }

  void _showDownloadFailedSnackBar(ReportExportJob job) {
    final messenger = reportExportMessengerKey.currentState;
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            job.downloadErrorMessage ??
                'Report download could not start. Try Download again.',
          ),
          action: SnackBarAction(
            label: 'Retry',
            onPressed: () => unawaited(download(job.id)),
          ),
        ),
      );
  }

  String _friendlyError(Object error) {
    final text = error.toString().toLowerCase();
    if (text.contains('permission') || text.contains('tier')) {
      return 'This report is not available for your current access.';
    }
    if (text.contains('branch')) {
      return 'This branch is not available for this report.';
    }
    if (text.contains('range') || text.contains('date')) {
      return 'Choose a valid date range and try again.';
    }
    return 'Report could not be prepared locally. Retry with fewer sections or a shorter date range.';
  }

  String _formatTime(DateTime value) {
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  @override
  void dispose() {
    for (final timer in _longRunningTimers.values) {
      timer.cancel();
    }
    _longRunningTimers.clear();
    super.dispose();
  }
}
