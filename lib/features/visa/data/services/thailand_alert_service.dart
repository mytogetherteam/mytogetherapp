import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:mytogetherapp/core/notifications/notification_service.dart';

/// Thailand Visa Categories for Tailored Legal Alerts
enum ThailandVisaCategory {
  mouWork,   // MOU / Non-B (Work Permit)
  dtv,       // DTV (Destination Thailand Visa)
  education, // Non-ED (Education / Language)
  tourist,   // Tourist / Visa-Exempt (60 Days)
  nonO,      // Non-O (Family / Retirement)
  ltr,       // LTR (Long-Term Resident)
}

/// Compliance Urgency Status for dynamic alerts
enum ComplianceUrgency {
  safe,      // Safe (> 30 days)
  warning,   // Needs attention (15 - 30 days)
  urgent,    // Critical action (< 15 days)
  overdue,   // Overdue / Expired
}

/// Result status returned by reminder/test notification actions so the UI can
/// show accurate feedback (instead of claiming success when permission is denied).
enum ThailandAlertStatus {
  success,
  permissionDenied,
  failed,
}

/// Service managing Thailand 90-Day (TM.47) and Visa Compliance Reminders
class ThailandAlertService {
  static final ThailandAlertService instance = ThailandAlertService._();
  ThailandAlertService._();

  static const String kChannelId = 'thailand_compliance_channel_v1';
  static const String kChannelName = 'Thailand Visa & Legal Compliance';
  static const String kChannelDesc =
      'Important reminders for 90-day reports, visa extensions, and work permits.';

  // Notification IDs
  static const int idTm47WindowOpen = 9001; // Day 75 (15 days before)
  static const int idTm47Urgent = 9002;     // Day 83 (7 days before)
  static const int idTm47Due = 9003;        // Day 90 (Due date)
  static const int idTm47Grace = 9004;      // Day 93 (3 days in grace)
  static const int idTm47Test = 9005;

  static const int idVisa30Days = 9011;
  static const int idVisa14Days = 9012;
  static const int idVisa3Days = 9013;
  static const int idVisaTest = 9014;

  static const int idWp30Days = 9021;
  static const int idWp14Days = 9022;
  static const int idWp3Days = 9023;

  // SharedPreferences Keys
  static const String keyTm47Reminder = 'thailand_tm47_reminder_enabled';
  static const String keyTm47SavedDateMs = 'tm47_saved_date_millis';
  static const String keySelectedVisa = 'thailand_selected_visa_category';
  static const String keyVisaExpiryMs = 'thailand_visa_expiry_ms';
  static const String keyWpExpiryMs = 'thailand_work_permit_expiry_ms';
  static const String keyVisaReminder = 'thailand_visa_reminder_enabled';

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _isTzInitialized = false;
  bool _isChannelReady = false;

  Future<void> _ensureTz() async {
    if (_isTzInitialized) return;
    try {
      tz_data.initializeTimeZones();
      final localLocation = _resolveLocalLocation();
      tz.setLocalLocation(localLocation);
      _isTzInitialized = true;
    } catch (e) {
      if (kDebugMode) debugPrint('ThailandAlertService TZ init error: $e');
    }
  }

  /// Resolves the device's real timezone location so 09:00 AM reminders fire
  /// at 09:00 AM local time instead of UTC.
  tz.Location _resolveLocalLocation() {
    final deviceOffset = DateTime.now().timeZoneOffset;

    // Fast-path for our primary regions (Thailand UTC+7, Myanmar UTC+6:30).
    if (deviceOffset == const Duration(hours: 7)) {
      return tz.getLocation('Asia/Bangkok');
    }
    if (deviceOffset == const Duration(hours: 6, minutes: 30)) {
      return tz.getLocation('Asia/Yangon');
    }

    // Match any timezone in the database whose current offset equals the device offset.
    for (final loc in tz.timeZoneDatabase.locations.values) {
      if (loc.currentTimeZone.offset == deviceOffset) {
        return loc;
      }
    }
    return tz.UTC;
  }

  /// Ensures `FlutterLocalNotificationsPlugin` is initialized and the Android
  /// compliance channel exists before showing or scheduling any notification.
  Future<void> _ensureReady() async {
    if (kIsWeb) return;
    try {
      await NotificationService().initialize();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('ThailandAlertService NotificationService init error: $e');
      }
    }

    if (!_isChannelReady) {
      try {
        final androidPlugin = _notifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        if (androidPlugin != null) {
          const channel = AndroidNotificationChannel(
            kChannelId,
            kChannelName,
            description: kChannelDesc,
            importance: Importance.max,
            playSound: true,
            enableVibration: true,
          );
          await androidPlugin.createNotificationChannel(channel);
        }
        _isChannelReady = true;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('ThailandAlertService channel init error: $e');
        }
      }
    }
  }

  /// Checks whether notification permission is already granted without showing
  /// a system prompt.
  Future<bool> hasNotificationPermission() async {
    if (kIsWeb) return false;
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _notifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        final enabled = await androidPlugin?.areNotificationsEnabled();
        return enabled ?? true;
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final iosPlugin = _notifications
            .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>();
        final status = await iosPlugin?.checkPermissions();
        return status?.isEnabled ?? false;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('hasNotificationPermission error: $e');
    }
    return true;
  }

  /// Ensures OS-level notification permission is granted on Android 13+ and iOS,
  /// prompting the user if not yet granted.
  Future<bool> ensureNotificationPermission() async {
    if (kIsWeb) return false;
    await _ensureReady();

    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _notifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        if (androidPlugin == null) return true;

        final alreadyEnabled = await androidPlugin.areNotificationsEnabled();
        if (alreadyEnabled == true) return true;

        final granted = await androidPlugin.requestNotificationsPermission();
        if (granted == true) return true;

        final recheck = await androidPlugin.areNotificationsEnabled();
        return recheck == true;
      }

      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final iosPlugin = _notifications
            .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin>();
        if (iosPlugin == null) return true;

        final current = await iosPlugin.checkPermissions();
        if (current?.isEnabled == true) return true;

        final granted = await iosPlugin.requestPermissions(
          alert: true,
          badge: true,
          sound: true,
        );
        return granted == true;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('ensureNotificationPermission error: $e');
    }
    return true;
  }

  /// Chooses exact alarms when permitted on Android 12+, otherwise falls back
  /// cleanly to `inexactAllowWhileIdle` so scheduling never fails with
  /// `exact_alarms_not_permitted`.
  Future<AndroidScheduleMode> _resolveAndroidScheduleMode() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return AndroidScheduleMode.inexactAllowWhileIdle;
    }
    try {
      final androidPlugin = _notifications
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      final canExact = await androidPlugin?.canScheduleExactNotifications();
      if (canExact == true) {
        return AndroidScheduleMode.exactAllowWhileIdle;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('canScheduleExactNotifications error: $e');
    }
    return AndroidScheduleMode.inexactAllowWhileIdle;
  }

  NotificationDetails _buildDetails({String? body}) {
    final android = AndroidNotificationDetails(
      kChannelId,
      kChannelName,
      channelDescription: kChannelDesc,
      importance: Importance.max,
      priority: Priority.high,
      icon: '@mipmap/launcher_icon',
      playSound: true,
      enableVibration: true,
      showWhen: true,
      styleInformation: (body != null && body.isNotEmpty)
          ? BigTextStyleInformation(body)
          : null,
    );
    const ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBanner: true,
      presentList: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.active,
    );
    return NotificationDetails(android: android, iOS: ios);
  }

  String _categoryShortLabel(ThailandVisaCategory cat) {
    switch (cat) {
      case ThailandVisaCategory.mouWork:
        return 'MOU / Non-B';
      case ThailandVisaCategory.dtv:
        return 'DTV Visa';
      case ThailandVisaCategory.education:
        return 'Non-ED Visa';
      case ThailandVisaCategory.tourist:
        return 'Tourist Visa';
      case ThailandVisaCategory.nonO:
        return 'Non-O Visa';
      case ThailandVisaCategory.ltr:
        return 'LTR Visa';
    }
  }

  /// Silently re-schedules any enabled reminders on app startup (without
  /// popping permission dialogs) so reminders survive OS/channel resets.
  Future<void> rescheduleSavedReminders() async {
    if (kIsWeb) return;
    try {
      final hasPerm = await hasNotificationPermission();
      if (!hasPerm) return;

      final prefs = await SharedPreferences.getInstance();

      final tm47Enabled = prefs.getBool(keyTm47Reminder) ?? true;
      final tm47Ms = prefs.getInt(keyTm47SavedDateMs);
      if (tm47Enabled && tm47Ms != null) {
        await scheduleTm47Notifications(
          DateTime.fromMillisecondsSinceEpoch(tm47Ms),
          requestPermission: false,
        );
      }

      final visaEnabled = prefs.getBool(keyVisaReminder) ?? true;
      final visaMs = prefs.getInt(keyVisaExpiryMs);
      if (visaEnabled && visaMs != null) {
        await scheduleVisaExpiryNotifications(
          DateTime.fromMillisecondsSinceEpoch(visaMs),
          requestPermission: false,
        );
      }

      final wpMs = prefs.getInt(keyWpExpiryMs);
      if (visaEnabled && wpMs != null) {
        await scheduleWorkPermitExpiryNotifications(
          DateTime.fromMillisecondsSinceEpoch(wpMs),
          requestPermission: false,
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('rescheduleSavedReminders error: $e');
    }
  }

  // ==========================================
  // 1. TM.47 90-DAY REMINDER SYSTEM
  // ==========================================

  Future<bool> isTm47ReminderEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(keyTm47Reminder) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<ThailandAlertStatus> setTm47ReminderEnabled(
    bool enabled, {
    DateTime? baseDate,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (enabled) {
        final granted = await ensureNotificationPermission();
        if (!granted) {
          await prefs.setBool(keyTm47Reminder, false);
          return ThailandAlertStatus.permissionDenied;
        }
        await prefs.setBool(keyTm47Reminder, true);

        DateTime? effectiveDate = baseDate;
        if (effectiveDate == null) {
          final savedMs = prefs.getInt(keyTm47SavedDateMs);
          if (savedMs != null) {
            effectiveDate = DateTime.fromMillisecondsSinceEpoch(savedMs);
          }
        }
        if (effectiveDate != null) {
          return await scheduleTm47Notifications(
            effectiveDate,
            requestPermission: false,
          );
        }
        return ThailandAlertStatus.success;
      } else {
        await prefs.setBool(keyTm47Reminder, false);
        await cancelTm47Notifications();
        return ThailandAlertStatus.success;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error setTm47ReminderEnabled: $e');
      return ThailandAlertStatus.failed;
    }
  }

  /// Schedules 4 real-world notification milestones for the 90-day report
  Future<ThailandAlertStatus> scheduleTm47Notifications(
    DateTime baseDate, {
    bool requestPermission = true,
  }) async {
    if (kIsWeb) return ThailandAlertStatus.failed;
    try {
      await _ensureReady();
      if (requestPermission) {
        final granted = await ensureNotificationPermission();
        if (!granted) return ThailandAlertStatus.permissionDenied;
      }
      await _ensureTz();
      await cancelTm47Notifications();

      final dueDate = DateTime(baseDate.year, baseDate.month, baseDate.day)
          .add(const Duration(days: 90));
      final now = DateTime.now();

      var attempted = 0;
      var scheduled = 0;

      // Milestone 1: 15 days before (Window opens - Day 75) at 09:00 AM
      final m1Date = dueDate.subtract(const Duration(days: 15));
      final m1Time = DateTime(m1Date.year, m1Date.month, m1Date.day, 9, 0);
      if (m1Time.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idTm47WindowOpen,
          scheduledTime: m1Time,
          title: '🔔 90-Day (TM.47) တင်သွင်းရန် ရက်စတင်ပါပြီ',
          body:
              'သတ်မှတ်ရက် မတိုင်မီ ၁၅ ရက်ကြိုတင်၍ အွန်လိုင်း (tm47.immigration.go.th) မှ ယခုပင် စတင်တင်သွင်းနိုင်ပါပြီ။',
          payload: 'tm47_reminder_window_open',
        )) {
          scheduled++;
        }
      }

      // Milestone 2: 7 days before (Urgent reminder - Day 83) at 09:00 AM
      final m2Date = dueDate.subtract(const Duration(days: 7));
      final m2Time = DateTime(m2Date.year, m2Date.month, m2Date.day, 9, 0);
      if (m2Time.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idTm47Urgent,
          scheduledTime: m2Time,
          title: '⚠️ 90-Day တင်သွင်းရန် ၇ ရက်သာ လိုပါတော့သည်',
          body:
              'ဒဏ်ကြေး ဘတ် ၂,၀၀၀ မကျသင့်စေရန် သတ်မှတ်ရက်မတိုင်မီ အချိန်မီ တင်သွင်းပါ။',
          payload: 'tm47_reminder_urgent',
        )) {
          scheduled++;
        }
      }

      // Milestone 3: Due date (Day 90) at 09:00 AM (or 1 min from now if due today after 09:00 AM)
      final isDueToday = dueDate.year == now.year &&
          dueDate.month == now.month &&
          dueDate.day == now.day;
      var m3Time = DateTime(dueDate.year, dueDate.month, dueDate.day, 9, 0);
      if (isDueToday && !m3Time.isAfter(now)) {
        m3Time = now.add(const Duration(minutes: 1));
      }
      if (m3Time.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idTm47Due,
          scheduledTime: m3Time,
          title: '🚨 ယနေ့သည် 90-Day နောက်ဆုံးရက် ဖြစ်ပါသည်',
          body:
              'ယနေ့ နောက်ဆုံးထား၍ အွန်လိုင်း သို့မဟုတ် လ.ဝ.က တွင် မပျက်မကွက် သတင်းပို့ပါ။',
          payload: 'tm47_reminder_due_date',
        )) {
          scheduled++;
        }
      }

      // Milestone 4: Grace Period (3 days in grace - Day 93) at 09:00 AM
      final m4Date = dueDate.add(const Duration(days: 3));
      final m4Time = DateTime(m4Date.year, m4Date.month, m4Date.day, 9, 0);
      if (m4Time.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idTm47Grace,
          scheduledTime: m4Time,
          title: '⏳ ၇ ရက် သက်ညှာခွင့် (Grace Period) အတွင်း ရောက်ရှိနေပါပြီ',
          body:
              'လ.ဝ.က ရုံးသို့ လူကိုယ်တိုင် အမြန်ဆုံး သွားရောက်တင်သွင်းပါ။ ရက်ကျော်ပါက ဒဏ်ကြေး ၂,၀၀၀ ဘတ် ကျသင့်ပါမည်။',
          payload: 'tm47_reminder_grace_period',
        )) {
          scheduled++;
        }
      }

      if (attempted > 0 && scheduled == 0) {
        return ThailandAlertStatus.failed;
      }
      return ThailandAlertStatus.success;
    } catch (e) {
      if (kDebugMode) debugPrint('Error scheduling TM47 notifications: $e');
      return ThailandAlertStatus.failed;
    }
  }

  Future<bool> _scheduleSingle({
    required int id,
    required DateTime scheduledTime,
    required String title,
    required String body,
    String? payload,
  }) async {
    final tzTime = tz.TZDateTime(
      tz.local,
      scheduledTime.year,
      scheduledTime.month,
      scheduledTime.day,
      scheduledTime.hour,
      scheduledTime.minute,
      scheduledTime.second,
    );
    final details = _buildDetails(body: body);
    final preferredMode = await _resolveAndroidScheduleMode();

    try {
      await _notifications.zonedSchedule(
        id: id,
        title: title,
        body: body,
        scheduledDate: tzTime,
        notificationDetails: details,
        androidScheduleMode: preferredMode,
        payload: payload,
      );
      return true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Schedule $id failed with $preferredMode: $e');
      }
      // Fallback to inexactAllowWhileIdle if exact alarm was rejected by Android 12+.
      if (preferredMode != AndroidScheduleMode.inexactAllowWhileIdle) {
        try {
          await _notifications.zonedSchedule(
            id: id,
            title: title,
            body: body,
            scheduledDate: tzTime,
            notificationDetails: details,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: payload,
          );
          return true;
        } catch (fallbackErr) {
          if (kDebugMode) {
            debugPrint('Fallback schedule $id also failed: $fallbackErr');
          }
        }
      }
      return false;
    }
  }

  Future<void> cancelTm47Notifications() async {
    if (kIsWeb) return;
    try {
      await _notifications.cancel(id: idTm47WindowOpen);
      await _notifications.cancel(id: idTm47Urgent);
      await _notifications.cancel(id: idTm47Due);
      await _notifications.cancel(id: idTm47Grace);
    } catch (_) {}
  }

  /// Sends a real, immediate test notification to verify sounds & banner.
  Future<ThailandAlertStatus> sendTestNotification({
    required String title,
    required String body,
    int? notificationId,
  }) async {
    if (kIsWeb) return ThailandAlertStatus.failed;
    try {
      await _ensureReady();
      final granted = await ensureNotificationPermission();
      if (!granted) {
        return ThailandAlertStatus.permissionDenied;
      }

      final id = notificationId ?? idTm47Test;
      // Clear previous test notification so repeated taps always trigger a fresh banner.
      try {
        await _notifications.cancel(id: id);
      } catch (_) {}

      await _notifications.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: _buildDetails(body: body),
        payload: json.encode({'type': 'compliance_test'}),
      );
      return ThailandAlertStatus.success;
    } catch (e) {
      if (kDebugMode) debugPrint('Failed sendTestNotification: $e');
      return ThailandAlertStatus.failed;
    }
  }

  // ==========================================
  // 2. VISA CATEGORY & COMPLIANCE ALERTS
  // ==========================================

  Future<ThailandVisaCategory> getSelectedCategory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final idx = prefs.getInt(keySelectedVisa);
      if (idx != null && idx >= 0 && idx < ThailandVisaCategory.values.length) {
        return ThailandVisaCategory.values[idx];
      }
    } catch (_) {}
    return ThailandVisaCategory.mouWork; // Default to MOU/Work
  }

  Future<void> setSelectedCategory(ThailandVisaCategory cat) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(keySelectedVisa, cat.index);
      // Re-schedule existing visa reminders so notification copy reflects the new visa type.
      final enabled = await isVisaReminderEnabled();
      final date = await getVisaExpiryDate();
      if (enabled && date != null && await hasNotificationPermission()) {
        await scheduleVisaExpiryNotifications(date, requestPermission: false);
      }
    } catch (_) {}
  }

  Future<DateTime?> getVisaExpiryDate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(keyVisaExpiryMs);
      if (ms != null) return DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {}
    return null;
  }

  Future<ThailandAlertStatus> setVisaExpiryDate(DateTime? date) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (date != null) {
        await prefs.setInt(keyVisaExpiryMs, date.millisecondsSinceEpoch);
        final enabled = await isVisaReminderEnabled();
        if (enabled) {
          return await scheduleVisaExpiryNotifications(date);
        }
        return ThailandAlertStatus.success;
      } else {
        await prefs.remove(keyVisaExpiryMs);
        await cancelVisaExpiryNotifications();
        return ThailandAlertStatus.success;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error setVisaExpiryDate: $e');
      return ThailandAlertStatus.failed;
    }
  }

  Future<DateTime?> getWorkPermitExpiryDate() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(keyWpExpiryMs);
      if (ms != null) return DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {}
    return null;
  }

  Future<ThailandAlertStatus> setWorkPermitExpiryDate(DateTime? date) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (date != null) {
        await prefs.setInt(keyWpExpiryMs, date.millisecondsSinceEpoch);
        final enabled = await isVisaReminderEnabled();
        if (enabled) {
          return await scheduleWorkPermitExpiryNotifications(date);
        }
        return ThailandAlertStatus.success;
      } else {
        await prefs.remove(keyWpExpiryMs);
        await cancelWorkPermitExpiryNotifications();
        return ThailandAlertStatus.success;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error setWorkPermitExpiryDate: $e');
      return ThailandAlertStatus.failed;
    }
  }

  Future<bool> isVisaReminderEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(keyVisaReminder) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<ThailandAlertStatus> setVisaReminderEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (enabled) {
        final granted = await ensureNotificationPermission();
        if (!granted) {
          await prefs.setBool(keyVisaReminder, false);
          return ThailandAlertStatus.permissionDenied;
        }
        await prefs.setBool(keyVisaReminder, true);

        ThailandAlertStatus status = ThailandAlertStatus.success;
        final date = await getVisaExpiryDate();
        if (date != null) {
          status = await scheduleVisaExpiryNotifications(
            date,
            requestPermission: false,
          );
        }
        final wpDate = await getWorkPermitExpiryDate();
        if (wpDate != null) {
          await scheduleWorkPermitExpiryNotifications(
            wpDate,
            requestPermission: false,
          );
        }
        return status;
      } else {
        await prefs.setBool(keyVisaReminder, false);
        await cancelVisaExpiryNotifications();
        await cancelWorkPermitExpiryNotifications();
        return ThailandAlertStatus.success;
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error setVisaReminderEnabled: $e');
      return ThailandAlertStatus.failed;
    }
  }

  Future<ThailandAlertStatus> scheduleVisaExpiryNotifications(
    DateTime expiryDate, {
    bool requestPermission = true,
  }) async {
    if (kIsWeb) return ThailandAlertStatus.failed;
    try {
      await _ensureReady();
      if (requestPermission) {
        final granted = await ensureNotificationPermission();
        if (!granted) return ThailandAlertStatus.permissionDenied;
      }
      await _ensureTz();
      await cancelVisaExpiryNotifications();

      final cat = await getSelectedCategory();
      final label = _categoryShortLabel(cat);
      final normalized =
          DateTime(expiryDate.year, expiryDate.month, expiryDate.day);
      final now = DateTime.now();

      var attempted = 0;
      var scheduled = 0;

      // 30 days before
      final d30 = normalized.subtract(const Duration(days: 30));
      final t30 = DateTime(d30.year, d30.month, d30.day, 9, 0);
      if (t30.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idVisa30Days,
          scheduledTime: t30,
          title: '⚠️ $label သက်တမ်းကုန်ရန် ၃၀ ရက်သာ လိုပါတော့သည်',
          body:
              'သက်တမ်းမကုန်မီ ကြိုတင်ပြင်ဆင်၍ လ.ဝ.က တွင် သက်တမ်းတိုးပါ။ ရက်ကျော်ပါက ဒဏ်ကြေး တစ်ရက်လျှင် ၅၀၀ ဘတ် ကျသင့်ပါမည်။',
          payload: 'visa_reminder_30d',
        )) {
          scheduled++;
        }
      }

      // 14 days before
      final d14 = normalized.subtract(const Duration(days: 14));
      final t14 = DateTime(d14.year, d14.month, d14.day, 9, 0);
      if (t14.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idVisa14Days,
          scheduledTime: t14,
          title: '🚨 $label သက်တမ်းတိုးရန် ၁၄ ရက်သာ လိုပါတော့သည်',
          body:
              'စာရွက်စာတမ်းများ ပြည့်စုံစွာ ယူဆောင်၍ အမြန်ဆုံး သက်တမ်းတိုးပါ။',
          payload: 'visa_reminder_14d',
        )) {
          scheduled++;
        }
      }

      // 3 days before (or 1 min from now if expiring within 3 days / today)
      final d3 = normalized.subtract(const Duration(days: 3));
      var t3 = DateTime(d3.year, d3.month, d3.day, 9, 0);
      final isTodayOrSoon = !normalized.isBefore(
            DateTime(now.year, now.month, now.day),
          ) &&
          !t3.isAfter(now);
      if (isTodayOrSoon) {
        t3 = now.add(const Duration(minutes: 1));
      }
      if (t3.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idVisa3Days,
          scheduledTime: t3,
          title: '⚡ အရေးကြီး: $label ၃ ရက်အတွင်း မပျက်မကွက် သက်တမ်းတိုးပါ',
          body:
              'Overstay ဖြစ်ပါက ဒဏ်ကြေးနှင့် နိုင်ငံတွင်း ပြန်လည်ဝင်ရောက်ခွင့် ပိတ်ပင်ခံရနိုင်ပါသည်။',
          payload: 'visa_reminder_3d',
        )) {
          scheduled++;
        }
      }

      if (attempted > 0 && scheduled == 0) {
        return ThailandAlertStatus.failed;
      }
      return ThailandAlertStatus.success;
    } catch (e) {
      if (kDebugMode) debugPrint('Error scheduleVisaExpiryNotifications: $e');
      return ThailandAlertStatus.failed;
    }
  }

  Future<ThailandAlertStatus> scheduleWorkPermitExpiryNotifications(
    DateTime expiryDate, {
    bool requestPermission = true,
  }) async {
    if (kIsWeb) return ThailandAlertStatus.failed;
    try {
      await _ensureReady();
      if (requestPermission) {
        final granted = await ensureNotificationPermission();
        if (!granted) return ThailandAlertStatus.permissionDenied;
      }
      await _ensureTz();
      await cancelWorkPermitExpiryNotifications();

      final normalized =
          DateTime(expiryDate.year, expiryDate.month, expiryDate.day);
      final now = DateTime.now();

      var attempted = 0;
      var scheduled = 0;

      final d30 = normalized.subtract(const Duration(days: 30));
      final t30 = DateTime(d30.year, d30.month, d30.day, 9, 0);
      if (t30.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idWp30Days,
          scheduledTime: t30,
          title: '⚠️ Work Permit သက်တမ်းကုန်ရန် ၃၀ ရက်သာ လိုပါတော့သည်',
          body: 'အလုပ်ရှင်နှင့် ကြိုတင်ညှိနှိုင်း၍ Work Permit သက်တမ်းတိုးရန် ပြင်ဆင်ပါ။',
          payload: 'wp_reminder_30d',
        )) {
          scheduled++;
        }
      }

      final d14 = normalized.subtract(const Duration(days: 14));
      final t14 = DateTime(d14.year, d14.month, d14.day, 9, 0);
      if (t14.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idWp14Days,
          scheduledTime: t14,
          title: '🚨 Work Permit သက်တမ်းတိုးရန် ၁၄ ရက်သာ လိုပါတော့သည်',
          body: 'Work Permit သက်တမ်းကုန်မသွားစေရန် အမြန်ဆုံး သက်တမ်းတိုးပါ။',
          payload: 'wp_reminder_14d',
        )) {
          scheduled++;
        }
      }

      final d3 = normalized.subtract(const Duration(days: 3));
      final t3 = DateTime(d3.year, d3.month, d3.day, 9, 0);
      if (t3.isAfter(now)) {
        attempted++;
        if (await _scheduleSingle(
          id: idWp3Days,
          scheduledTime: t3,
          title: '⚡ အရေးကြီး: Work Permit ၃ ရက်အတွင်း သက်တမ်းတိုးပါ',
          body: 'Work Permit မရှိဘဲ အလုပ်လုပ်ပါက ပြင်းထန်သော ဒဏ်ကြေးနှင့် ဥပဒေအရေးယူမှု ခံရနိုင်ပါသည်။',
          payload: 'wp_reminder_3d',
        )) {
          scheduled++;
        }
      }

      if (attempted > 0 && scheduled == 0) {
        return ThailandAlertStatus.failed;
      }
      return ThailandAlertStatus.success;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error scheduleWorkPermitExpiryNotifications: $e');
      }
      return ThailandAlertStatus.failed;
    }
  }

  Future<void> cancelVisaExpiryNotifications() async {
    if (kIsWeb) return;
    try {
      await _notifications.cancel(id: idVisa30Days);
      await _notifications.cancel(id: idVisa14Days);
      await _notifications.cancel(id: idVisa3Days);
    } catch (_) {}
  }

  Future<void> cancelWorkPermitExpiryNotifications() async {
    if (kIsWeb) return;
    try {
      await _notifications.cancel(id: idWp30Days);
      await _notifications.cancel(id: idWp14Days);
      await _notifications.cancel(id: idWp3Days);
    } catch (_) {}
  }
}
