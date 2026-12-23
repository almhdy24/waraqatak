import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import '../localization/sync_strings.dart';
import '../sync/sync_gate.dart';
import '../sync/sync_service.dart';
import 'app_design_tokens.dart';

enum SyncHeadline {
  notSetUp,
  ready,
  active,
  preparing,
  receiving,
  syncing,
  waiting,
  waitingPeer,
  waitingData,
  attention,
  review,
  paused,
  unavailable;

  String text(AppLocalizations l) => switch (this) {
    notSetUp => l.syncStatusNotSetUp,
    ready => l.syncStatusReady,
    active => l.syncStatusActive,
    preparing => l.syncPreparing,
    receiving => l.syncReceiving,
    syncing => l.syncStatusSyncing,
    waiting => l.syncStatusOffline,
    waitingPeer => l.syncStatusWaitingPeer,
    waitingData => l.syncStatusWaitingData,
    attention => l.syncStatusAttention,
    review => l.syncStatusReview,
    paused => l.syncStatusPaused,
    unavailable => l.syncServiceUnavailable,
  };

  IconData get icon => switch (this) {
    notSetUp => Icons.devices_outlined,
    ready => Icons.add_link,
    active => Icons.check_circle_outline,
    preparing || receiving || syncing => Icons.sync,
    waiting || waitingPeer || waitingData => Icons.schedule,
    attention || review => Icons.info_outline,
    paused || unavailable => Icons.pause_circle_outline,
  };

  Color color(BuildContext context) => switch (this) {
    active => AppDesignTokens.semanticSuccess(context),
    attention || review => AppDesignTokens.semanticWarning(context),
    ready || preparing || receiving || syncing => Theme.of(context).colorScheme.primary,
    _ => Theme.of(context).colorScheme.onSurfaceVariant,
  };
}

enum SyncPrimary {
  setup,
  link,
  sync,
  resume,
  review,
  retryFlags,
  checkLicence,
  openLicence,
  openHealth,
  mobileData,
  report,
  none,
}

/// Presentation only. The service still decides whether an operation is allowed.
/// A null roster means we have not loaded it yet, not that there are no peers.
class SyncPresentation {
  const SyncPresentation(this.headline, this.primary, {this.issue, this.block = SyncBlock.none});

  final SyncHeadline headline;
  final SyncPrimary primary;
  final String? issue;
  final SyncBlock block;

  static bool isSetup(SyncStatus status) =>
      !status.linked || status.link == SyncLink.off || status.block == SyncBlock.ownerOff;

  String? explanation(AppLocalizations l) {
    if (issue != null) return l.syncErrorText(issue!);
    if (block != SyncBlock.none) return l.syncBlockText(block);
    return switch (headline) {
      SyncHeadline.ready => l.syncNoPcYet,
      SyncHeadline.preparing => l.syncFirstProgress,
      SyncHeadline.receiving => l.syncImportingNote,
      _ => null,
    };
  }

  static SyncHeadline issueHeadline(String code) => switch (code) {
    'owner_off' || 'not_member' => SyncHeadline.notSetUp,
    'paused' => SyncHeadline.paused,
    'sync_disabled' => SyncHeadline.unavailable,
    'pc_not_found' || 'unknown_device' => SyncHeadline.waitingPeer,
    'cursor_expired' || 'snapshot_unavailable' || 'snapshot_key_missing' || 'needs_snapshot' ||
    'relay_gap' => SyncHeadline.waitingData,
    'offline' || 'server_unreachable' || 'transport' || 'server_busy' || 'busy' || 'rate_limited' ||
    'unavailable' || 'relay_disabled' || 'mobile_data_off' || 'battery_saver' || 'flags_missing' => SyncHeadline.waiting,
    _ => SyncHeadline.attention,
  };

  static bool serious(String code) => switch (code) {
    'verify_failed' || 'bad_signature' || 'bad_envelope' || 'equivocation' || 'replica_not_owned' ||
    'wrap_open_failed' || 'code_mismatch' || 'device_revoked' || 'denied' || 'secret_storage' => true,
    _ => false,
  };

  static SyncPrimary _recovery(String code) => switch (code) {
    'licence_invalid' || 'licence_required' || 'licence_not_activated' => SyncPrimary.openLicence,
    'hello_required' || 'licence_stale' => SyncPrimary.checkLicence,
    'paid_mismatch' => SyncPrimary.openHealth,
    'mobile_data_off' => SyncPrimary.mobileData,
    'flags_missing' => SyncPrimary.retryFlags,
    'sync_disabled' => SyncPrimary.none,
    'paused' => SyncPrimary.resume,
    'group_quota' || 'too_large' || 'verify_failed' || 'relay_route_missing' || 'not_found' ||
    'licence_legacy_key' || 'bad_signature' || 'bad_envelope' || 'equivocation' ||
    'replica_not_owned' || 'wrap_open_failed' => SyncPrimary.report,
    _ => SyncPrimary.sync,
  };

  static SyncPresentation resolve(
    SyncStatus status, {
    SyncBlock? setupBlock,
    String? setupError,
    String? lastFlagsIssue,
    String? lastLicenceIssue,
    List<SyncDevice>? devices,
  }) {
    if (status.firstSync) {
      return SyncPresentation(status.needsSnapshot ? SyncHeadline.receiving : SyncHeadline.preparing, SyncPrimary.sync);
    }
    final off = isSetup(status);
    final block = off ? setupBlock ?? (status.linked ? SyncBlock.ownerOff : status.block) : status.block;
    switch (block) {
      case SyncBlock.serviceOff:
        if (lastFlagsIssue != null) {
          return SyncPresentation(
            issueHeadline(lastFlagsIssue),
            SyncPrimary.retryFlags,
            issue: lastFlagsIssue,
            block: block,
          );
        }
        return SyncPresentation(SyncHeadline.unavailable, SyncPrimary.none, block: block);
      case SyncBlock.updateRequired:
        return SyncPresentation(SyncHeadline.attention, SyncPrimary.none, block: block);
      case SyncBlock.licenceNeeded:
      case SyncBlock.licenceNeedsInternet:
        final open =
            block == SyncBlock.licenceNeeded ||
            (lastLicenceIssue != null && _recovery(lastLicenceIssue) == SyncPrimary.openLicence);
        return SyncPresentation(
          SyncHeadline.attention,
          lastLicenceIssue == 'licence_legacy_key'
              ? SyncPrimary.report
              : open
              ? SyncPrimary.openLicence
              : SyncPrimary.checkLicence,
          issue: lastLicenceIssue,
          block: block,
        );
      case SyncBlock.paused:
        return SyncPresentation(SyncHeadline.paused, SyncPrimary.resume, block: block);
      case SyncBlock.none:
      case SyncBlock.ownerOff:
        break;
    }
    if (off) {
      if (setupError != null) {
        final recovery = _recovery(setupError);
        return SyncPresentation(
          issueHeadline(setupError),
          recovery == SyncPrimary.sync ? SyncPrimary.setup : recovery,
          issue: setupError,
        );
      }
      return const SyncPresentation(SyncHeadline.notSetUp, SyncPrimary.setup);
    }
    if (status.link == SyncLink.paused) {
      return const SyncPresentation(SyncHeadline.paused, SyncPrimary.resume, block: SyncBlock.paused);
    }
    if (status.link == SyncLink.syncing) {
      return const SyncPresentation(SyncHeadline.syncing, SyncPrimary.sync);
    }

    final code = status.error;
    final problem = code == null ? null : SyncPresentation(issueHeadline(code), _recovery(code), issue: code);
    if (problem != null &&
        !const {SyncHeadline.waiting, SyncHeadline.waitingData, SyncHeadline.waitingPeer}.contains(problem.headline)) {
      return problem;
    }
    if (status.needsSnapshot) {
      return const SyncPresentation(SyncHeadline.waitingData, SyncPrimary.sync);
    }
    if (status.conflicts > 0) {
      return const SyncPresentation(SyncHeadline.review, SyncPrimary.review);
    }
    if (problem != null) return problem;
    if (status.admin && devices != null && !devices.any((d) => !d.me && !d.revoked)) {
      return const SyncPresentation(SyncHeadline.ready, SyncPrimary.link);
    }
    return SyncPresentation(switch (status.link) {
      SyncLink.attention => SyncHeadline.attention,
      SyncLink.local || SyncLink.internet => SyncHeadline.active,
      _ => SyncHeadline.waiting,
    }, SyncPrimary.sync);
  }
}
