package com.localdiary.app

import android.Manifest
import android.content.pm.PackageManager
import android.provider.CalendarContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var pendingCall: MethodCall? = null
    private var pendingResult: MethodChannel.Result? = null
    private val calendarPermissionRequest = 18471

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "sengmao.diary/calendar")
            .setMethodCallHandler { call, result ->
                if (call.method != "listCalendars" && call.method != "readHolidays") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (checkSelfPermission(Manifest.permission.READ_CALENDAR) !=
                    PackageManager.PERMISSION_GRANTED) {
                    if (pendingResult != null) {
                        result.error("busy", "正在请求日历权限", null)
                    } else {
                        pendingCall = call
                        pendingResult = result
                        requestPermissions(
                            arrayOf(Manifest.permission.READ_CALENDAR),
                            calendarPermissionRequest,
                        )
                    }
                    return@setMethodCallHandler
                }
                runCalendarCall(call, result)
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != calendarPermissionRequest) return
        val call = pendingCall
        val result = pendingResult
        pendingCall = null
        pendingResult = null
        if (result == null || call == null) return
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            runCalendarCall(call, result)
        } else {
            result.error("permission_denied", "未获得日历读取权限", null)
        }
    }

    private fun runCalendarCall(call: MethodCall, result: MethodChannel.Result) {
        Thread {
            try {
                val data = if (call.method == "listCalendars") {
                    listCalendars()
                } else {
                    readHolidays(call)
                }
                runOnUiThread { result.success(data) }
            } catch (error: Exception) {
                runOnUiThread { result.error("calendar_error", error.message, null) }
            }
        }.start()
    }

    private fun listCalendars(): List<Map<String, Any>> {
        val calendars = mutableListOf<Map<String, Any>>()
        val projection = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
            CalendarContract.Calendars.VISIBLE,
        )
        contentResolver.query(CalendarContract.Calendars.CONTENT_URI, projection,
            null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                if (cursor.getInt(2) != 1) continue
                calendars.add(mapOf(
                    "id" to cursor.getLong(0),
                    "name" to (cursor.getString(1) ?: "未命名日历"),
                ))
            }
        }
        return calendars
    }

    private fun readHolidays(call: MethodCall): List<Map<String, Any>> {
        val start = call.argument<Long>("start")
            ?: throw IllegalArgumentException("缺少开始日期")
        val end = call.argument<Long>("end")
            ?: throw IllegalArgumentException("缺少结束日期")
        val ids = (call.argument<List<Number>>("calendarIds") ?: emptyList())
            .map { it.toLong() }.toSet()
        if (ids.isEmpty() || end <= start || end - start > 370L * 86400000L) {
            return emptyList()
        }
        val projection = arrayOf(
            CalendarContract.Instances.CALENDAR_ID,
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.ALL_DAY,
        )
        val holidays = mutableListOf<Map<String, Any>>()
        CalendarContract.Instances.query(contentResolver, projection, start, end)?.use { cursor ->
            while (cursor.moveToNext()) {
                if (!ids.contains(cursor.getLong(0))) continue
                val title = cursor.getString(1)?.trim().orEmpty()
                if (title.isEmpty()) continue
                val formatter = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT)
                formatter.timeZone = if (cursor.getInt(3) == 1) {
                    TimeZone.getTimeZone("UTC")
                } else {
                    TimeZone.getDefault()
                }
                holidays.add(mapOf(
                    "date" to formatter.format(Date(cursor.getLong(2))),
                    "title" to title,
                ))
            }
        }
        return holidays.distinctBy { "${it["date"]}|${it["title"]}" }
    }
}
