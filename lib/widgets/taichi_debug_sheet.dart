import 'package:easy_ads_flutter/easy_ads_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../core/constants/app_constants.dart';
import '../core/theme/app_colors.dart';
import '../core/utils/app_toast.dart';
import '../services/firebase_remote_config_service.dart';

/// Remote-Config-gated (`show_taichi_debug`) QA panel for simulating paid ad
/// impressions and inspecting live Taichi tROAS cache & Adjust token dispatch.
class TaichiDebugSheet extends StatefulWidget {
  const TaichiDebugSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceSheet,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20.r)),
      ),
      builder: (_) => const TaichiDebugSheet(),
    );
  }

  @override
  State<TaichiDebugSheet> createState() => _TaichiDebugSheetState();
}

class _TaichiDebugSheetState extends State<TaichiDebugSheet> {
  TaichiDebugSnapshot? _snapshot;
  List<String> _lastTriggered = const [];
  String? _lastActionLabel;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadSnapshot();
  }

  Future<void> _loadSnapshot() async {
    final snap = await EasyTaichiService().getDebugSnapshot();
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
    });
  }

  Future<void> _simulatePaidAd(int valueMicros, String label) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final triggered = await EasyTaichiService().postTaichiEvent(
        valueMicros.toDouble(),
      );
      final snap = await EasyTaichiService().getDebugSnapshot();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _lastTriggered = triggered;
        _lastActionLabel = label;
      });
      final msg = triggered.isEmpty
          ? 'Simulated $label (no threshold hit yet)'
          : 'Fired ${triggered.length}: ${triggered.join(', ')}';
      AppToast.show(context, msg);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _resetCache() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await EasyTaichiService().clearCache();
      final snap = await EasyTaichiService().getDebugSnapshot();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _lastTriggered = const [];
        _lastActionLabel = 'Cache Reset';
      });
      AppToast.show(context, 'Cleared all Taichi cache keys');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _refreshRemoteConfig() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await FirebaseRemoteConfigService.fetchLatest();
      final snap = await EasyTaichiService().getDebugSnapshot();
      if (!mounted) return;
      setState(() {
        _snapshot = snap;
        _lastActionLabel = 'RC Refreshed';
      });
      AppToast.show(
        context,
        'Remote Config refreshed (type=${snap.strategyType})',
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String _strategyLabel(int type) {
    switch (type) {
      case 0:
        return '0 (OFF)';
      case 1:
        return '1 (Strategy 1 — No Reset)';
      case 2:
        return '2 (Strategy 2 — Bucket Reset)';
      default:
        return '$type (OFF)';
    }
  }

  String _formatUsd(int micros) {
    final usd = micros / 1000000.0;
    return '\$${usd.toStringAsFixed(4)}';
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    final maxHeight = MediaQuery.of(context).size.height * 0.82;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16.w, 12.h, 16.w, 16.h),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36.w,
                  height: 4.h,
                  decoration: BoxDecoration(
                    color: AppColors.textWhite24,
                    borderRadius: BorderRadius.circular(2.r),
                  ),
                ),
              ),
              SizedBox(height: 12.h),
              Row(
                children: [
                  Icon(Icons.bug_report_rounded,
                      color: AppColors.gold, size: 22.sp),
                  SizedBox(width: 8.w),
                  Expanded(
                    child: Text(
                      'Taichi Debug (tROAS)',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 16.sp,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _busy ? null : _refreshRemoteConfig,
                    icon: Icon(Icons.refresh_rounded, size: 16.sp),
                    label: Text('Refresh RC', style: TextStyle(fontSize: 12.sp)),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.gold,
                      padding: EdgeInsets.symmetric(horizontal: 8.w),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded,
                        color: AppColors.textWhite60),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              SizedBox(height: 8.h),
              Container(
                padding: EdgeInsets.all(10.w),
                decoration: BoxDecoration(
                  color: AppColors.profileTileBg,
                  borderRadius: BorderRadius.circular(12.r),
                  border: Border.all(color: AppColors.borderLight),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'taichi_threshold_type: '
                      '${snap == null ? '...' : _strategyLabel(snap.strategyType)}',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 12.5.sp,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (snap != null && snap.strategyType == 1) ...[
                      SizedBox(height: 4.h),
                      Text(
                        'Shared troas_cache: ${_formatUsd(snap.sharedCacheMicros)} '
                        '(${snap.sharedCacheMicros} micros)',
                        style: TextStyle(
                          color: AppColors.textWhite70,
                          fontSize: 11.5.sp,
                        ),
                      ),
                    ],
                    if (_lastActionLabel != null) ...[
                      SizedBox(height: 4.h),
                      Text(
                        _lastTriggered.isEmpty
                            ? 'Last ($_lastActionLabel): no threshold triggered'
                            : 'Last ($_lastActionLabel) fired (${_lastTriggered.length}): '
                                '${_lastTriggered.join(', ')}',
                        style: TextStyle(
                          color: _lastTriggered.isEmpty
                              ? AppColors.textWhite60
                              : AppColors.gold,
                          fontSize: 11.5.sp,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(height: 12.h),
              Text(
                'Simulate Paid Ad Revenue (Firebase + Adjust)',
                style: TextStyle(
                  color: AppColors.textWhite70,
                  fontSize: 12.sp,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: 8.h),
              Wrap(
                spacing: 8.w,
                runSpacing: 8.h,
                children: [
                  _SimButton(
                    label: '+\$0.003',
                    busy: _busy,
                    onTap: () => _simulatePaidAd(3000, '+\$0.003'),
                  ),
                  _SimButton(
                    label: '+\$0.01',
                    busy: _busy,
                    onTap: () => _simulatePaidAd(10000, '+\$0.01'),
                  ),
                  _SimButton(
                    label: '+\$0.02',
                    busy: _busy,
                    onTap: () => _simulatePaidAd(20000, '+\$0.02'),
                  ),
                  _SimButton(
                    label: '+\$0.05',
                    busy: _busy,
                    onTap: () => _simulatePaidAd(50000, '+\$0.05'),
                  ),
                  _SimButton(
                    label: '+\$0.15 (All 9)',
                    busy: _busy,
                    highlight: true,
                    onTap: () => _simulatePaidAd(150000, '+\$0.15'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _resetCache,
                    icon: Icon(Icons.delete_outline_rounded, size: 15.sp),
                    label: Text('Reset Cache',
                        style: TextStyle(fontSize: 12.sp)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.secondaryOrange,
                      side: const BorderSide(color: AppColors.secondaryOrange),
                      padding: EdgeInsets.symmetric(
                          horizontal: 10.w, vertical: 8.h),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
              SizedBox(height: 12.h),
              Text(
                'Thresholds & Local Cache (9 Milestones)',
                style: TextStyle(
                  color: AppColors.textWhite70,
                  fontSize: 12.sp,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: 6.h),
              Flexible(
                child: snap == null
                    ? const Center(child: CircularProgressIndicator())
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: snap.thresholds.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1.h, color: AppColors.borderLight),
                        itemBuilder: (context, index) {
                          final t = snap.thresholds[index];
                          final rawToken =
                              AppConstants.adjustTaichiEventTokens[t.eventName]
                                      ?.trim() ??
                                  '';
                          final token = rawToken.isEmpty ? '(unset)' : rawToken;
                          final cached =
                              snap.perThresholdCacheMicros[t.eventName] ?? 0;
                          final reached =
                              snap.perThresholdReached[t.eventName] ?? false;

                          final statusText = snap.strategyType == 1
                              ? (reached ? 'Reached' : 'Pending')
                              : '${_formatUsd(cached)} / ${_formatUsd(t.thresholdMicros)}';

                          return Padding(
                            padding: EdgeInsets.symmetric(vertical: 7.h),
                            child: Row(
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: Text(
                                    t.eventName,
                                    style: TextStyle(
                                      color: AppColors.textPrimary,
                                      fontSize: 12.sp,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  flex: 2,
                                  child: Text(
                                    token,
                                    style: TextStyle(
                                      color: AppColors.gold,
                                      fontSize: 11.5.sp,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                ),
                                Expanded(
                                  flex: 4,
                                  child: Text(
                                    statusText,
                                    textAlign: TextAlign.right,
                                    style: TextStyle(
                                      color: (snap.strategyType == 1 && reached)
                                          ? AppColors.gold
                                          : AppColors.textWhite70,
                                      fontSize: 11.5.sp,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SimButton extends StatelessWidget {
  final String label;
  final bool busy;
  final bool highlight;
  final VoidCallback onTap;

  const _SimButton({
    required this.label,
    required this.busy,
    required this.onTap,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: busy ? null : onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: highlight ? AppColors.gold : AppColors.profileTileBg,
        foregroundColor: highlight ? AppColors.background : AppColors.textPrimary,
        side: BorderSide(
          color: highlight ? AppColors.gold : AppColors.borderLight,
        ),
        padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w600),
      ),
    );
  }
}
