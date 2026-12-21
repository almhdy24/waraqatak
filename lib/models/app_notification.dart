/// Model representing an in-app announcement / operational notification.
class AppNotification {
  final int? id;
  final int serverId;
  final String title;
  final String body;
  final String? actionUrl;
  final String? targetAudience;
  final DateTime publishedAt;
  final DateTime? expiresAt;
  final bool isRead;
  final DateTime? readAt;
  final DateTime syncedAt;
  final bool dismissible;

  const AppNotification({
    this.id,
    required this.serverId,
    required this.title,
    required this.body,
    this.actionUrl,
    this.targetAudience,
    required this.publishedAt,
    this.expiresAt,
    this.isRead = false,
    this.readAt,
    required this.syncedAt,
    this.dismissible = true,
  });

  /// Local licence alerts that stay in the inbox until the licence state changes
  /// (trial expiring/expired, licence expiring/expired/revoked). The licence
  /// service recreates them, so they must survive "clear all".
  static const Set<int> pinnedIds = {-102, -103, -105, -106, -107};

  /// Value written to the legacy `category` column. The column is NOT NULL in
  /// databases created by earlier versions, so inserts still need some value;
  /// the app never reads it.
  static const String legacyCategoryValue = '';

  /// Replies from support to the user's own feedback are stored in the same
  /// table under ids at or below this base, so they cannot collide with server
  /// notices (positive) or the local licence alerts (-101 to -108).
  static const int feedbackReplyBase = -(1 << 40);

  static bool isFeedbackReplyId(int serverId) => serverId <= feedbackReplyBase;

  /// A support reply to the user's feedback. Shown as a normal item; its title
  /// is worded by the screen in the current language.
  bool get isFeedbackReply => isFeedbackReplyId(serverId);

  /// Local licence and trial alerts (see `LicenseNotificationService`). Their
  /// text is worded by the screen from the id, never stored in a language.
  static const int licenseAlertFirst = -108;
  static const int licenseAlertLast = -101;

  static bool isLicenseAlertId(int serverId) =>
      serverId >= licenseAlertFirst && serverId <= licenseAlertLast;

  bool get isLicenseAlert => isLicenseAlertId(serverId);

  /// Prefix of [targetAudience] on a licence alert row; the rest is a
  /// parameter such as `days=5` or `exp=2027-04-03`.
  static const String licenseAlertPrefix = 'alert:';

  /// Prefix of [targetAudience] on a reply row; the rest is the ticket id.
  static const String feedbackTicketPrefix = 'feedback:';

  /// The feedback ticket a reply belongs to, or null for any other item.
  String? get feedbackTicketId {
    final t = targetAudience;
    if (!isFeedbackReply || t == null || !t.startsWith(feedbackTicketPrefix)) {
      return null;
    }
    return t.substring(feedbackTicketPrefix.length);
  }

  bool get isExpired {
    if (expiresAt == null) return false;
    return expiresAt!.isBefore(DateTime.now());
  }

  /// Whether this notification can be dismissed / deleted by the user.
  /// Pinned licence alerts are strictly non-dismissible.
  bool get isDismissible => dismissible && !pinnedIds.contains(serverId);

  factory AppNotification.fromJson(Map<String, dynamic> json) {
    final rawDismissible = json['dismissible'];
    final isDismissible = rawDismissible is bool
        ? rawDismissible
        : (rawDismissible == 1 || rawDismissible == null);

    return AppNotification(
      serverId: (json['id'] as num).toInt(),
      title: json['title'] as String? ?? '',
      body: json['body'] as String? ?? '',
      actionUrl: json['action_url'] as String? ?? json['action'] as String?,
      targetAudience: json['target_audience'] as String?,
      publishedAt:
          DateTime.tryParse(json['published_at'] as String? ?? '') ??
          DateTime.now(),
      expiresAt: json['expires_at'] != null
          ? DateTime.tryParse(json['expires_at'] as String)
          : null,
      isRead: json['is_read'] == true,
      readAt: json['read_at'] != null
          ? DateTime.tryParse(json['read_at'] as String)
          : null,
      syncedAt: DateTime.now(),
      dismissible: isDismissible,
    );
  }

  factory AppNotification.fromDb(Map<String, dynamic> map) {
    return AppNotification(
      id: map['id'] as int?,
      serverId: map['server_id'] as int,
      title: map['title'] as String,
      body: map['body'] as String,
      actionUrl: map['action_url'] as String?,
      targetAudience: map['target_audience'] as String?,
      publishedAt:
          DateTime.tryParse(map['published_at'] as String? ?? '') ??
          DateTime.now(),
      expiresAt: map['expires_at'] != null
          ? DateTime.tryParse(map['expires_at'] as String)
          : null,
      isRead: (map['is_read'] as int? ?? 0) == 1,
      readAt: map['read_at'] != null
          ? DateTime.tryParse(map['read_at'] as String)
          : null,
      syncedAt:
          DateTime.tryParse(map['synced_at'] as String? ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toDbMap() {
    final map = <String, dynamic>{
      'server_id': serverId,
      'title': title,
      'body': body,
      'category': legacyCategoryValue,
      'action_url': actionUrl,
      'target_audience': targetAudience,
      'published_at': publishedAt.toIso8601String(),
      'expires_at': expiresAt?.toIso8601String(),
      'is_read': isRead ? 1 : 0,
      'read_at': readAt?.toIso8601String(),
      'synced_at': syncedAt.toIso8601String(),
    };
    if (id != null) {
      map['id'] = id;
    }
    return map;
  }

  AppNotification copyWith({
    int? id,
    int? serverId,
    String? title,
    String? body,
    String? actionUrl,
    String? targetAudience,
    DateTime? publishedAt,
    DateTime? expiresAt,
    bool? isRead,
    DateTime? readAt,
    DateTime? syncedAt,
    bool? dismissible,
  }) {
    return AppNotification(
      id: id ?? this.id,
      serverId: serverId ?? this.serverId,
      title: title ?? this.title,
      body: body ?? this.body,
      actionUrl: actionUrl ?? this.actionUrl,
      targetAudience: targetAudience ?? this.targetAudience,
      publishedAt: publishedAt ?? this.publishedAt,
      expiresAt: expiresAt ?? this.expiresAt,
      isRead: isRead ?? this.isRead,
      readAt: readAt ?? this.readAt,
      syncedAt: syncedAt ?? this.syncedAt,
      dismissible: dismissible ?? this.dismissible,
    );
  }
}
