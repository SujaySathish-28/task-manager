package com.taskflow.taskflow_mobile

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.LauncherActivityInfo
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Process
import android.provider.ContactsContract
import android.provider.Settings
import java.util.Locale

/**
 * Allowlisted Android device actions used by the voice assistant.
 *
 * The AI backend only sends a validated action name and a human-friendly name
 * (app name, contact name, or setting key). Package names and phone numbers
 * are always resolved here on-device, and every operation uses official
 * Android intents. Nothing here silently uninstalls apps, places calls, toggles
 * protected radios, or uploads contacts.
 */
internal object DeviceActions {
    private const val MAX_NAME_LENGTH = 100
    private const val MAX_CONTACTS = 12
    private const val MAX_LIST_CONTACTS = 2000
    private const val MAX_PHONE_LENGTH = 30
    private val PACKAGE_NAME = Regex("^[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+$")
    private val PHONE_CHARS = Regex("^[0-9+*#()\\s.,-]+$")

    class DeviceActionException(val code: String, override val message: String) :
        Exception(message)

    private data class LauncherApp(
        val packageName: String,
        val label: String,
        val componentName: ComponentName,
    )

    /**
     * Settings screens the assistant may open. Settings that would toggle
     * protected radios are opened as UI screens only; the user remains in
     * control inside Android Settings.
     */
    private val SETTINGS_ACTIONS: Map<String, String> = mapOf(
        "settings" to Settings.ACTION_SETTINGS,
        "wifi" to Settings.ACTION_WIFI_SETTINGS,
        "bluetooth" to Settings.ACTION_BLUETOOTH_SETTINGS,
        "location" to Settings.ACTION_LOCATION_SOURCE_SETTINGS,
        "sound" to Settings.ACTION_SOUND_SETTINGS,
        "display" to Settings.ACTION_DISPLAY_SETTINGS,
        "battery" to Settings.ACTION_BATTERY_SAVER_SETTINGS,
        "data_usage" to Settings.ACTION_DATA_USAGE_SETTINGS,
        "airplane_mode" to Settings.ACTION_AIRPLANE_MODE_SETTINGS,
        "nfc" to Settings.ACTION_NFC_SETTINGS,
        "device_info" to Settings.ACTION_DEVICE_INFO_SETTINGS,
        "security" to Settings.ACTION_SECURITY_SETTINGS,
        "accessibility" to Settings.ACTION_ACCESSIBILITY_SETTINGS,
        "apps" to Settings.ACTION_APPLICATION_SETTINGS,
        "notifications" to Settings.ACTION_APP_NOTIFICATION_SETTINGS,
        "date_time" to Settings.ACTION_DATE_SETTINGS,
        "language" to Settings.ACTION_LOCALE_SETTINGS,
        "storage" to Settings.ACTION_INTERNAL_STORAGE_SETTINGS,
    )

    fun openApplication(context: Context, rawName: String): Map<String, Any?> {
        val query = validateName(rawName, "app name")
        val app = resolveLauncherApp(context, query)
        val intent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_LAUNCHER)
            component = app.componentName
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        }
        try {
            context.startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            throw DeviceActionException(
                "app_open_failed",
                "${app.label} can't be opened on this device.",
            )
        } catch (_: SecurityException) {
            throw DeviceActionException(
                "app_open_failed",
                "Android did not allow opening ${app.label}.",
            )
        }
        return mapOf(
            "ok" to true,
            "packageName" to app.packageName,
            "label" to app.label,
        )
    }

    fun findUninstallableApplication(context: Context, rawName: String): Map<String, Any?> {
        val query = validateName(rawName, "app name")
        val app = resolveLauncherApp(context, query)
        ensureUninstallable(context, app.packageName, app.label)
        return mapOf(
            "ok" to true,
            "packageName" to app.packageName,
            "label" to app.label,
        )
    }

    /**
     * Opens Android's own uninstall confirmation screen. This never removes an
     * app by itself; the system package installer asks the user to approve.
     */
    fun requestUninstall(context: Context, rawPackageName: String): Map<String, Any?> {
        val packageName = rawPackageName.trim()
        if (!PACKAGE_NAME.matches(packageName)) {
            throw DeviceActionException("invalid_package", "That app could not be identified.")
        }
        val label = applicationLabel(context, packageName)
        ensureUninstallable(context, packageName, label)
        val intent = Intent(
            Intent.ACTION_DELETE,
            Uri.fromParts("package", packageName, null),
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            context.startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            throw DeviceActionException(
                "uninstall_unavailable",
                "This device doesn't provide an app uninstall screen.",
            )
        } catch (_: SecurityException) {
            throw DeviceActionException(
                "uninstall_unavailable",
                "Android did not allow opening the uninstall screen.",
            )
        }
        return mapOf(
            "ok" to true,
            "packageName" to packageName,
            "label" to label,
        )
    }

    fun searchContacts(context: Context, rawQuery: String): Map<String, Any?> {
        ensureContactsPermission(context)
        val query = validateName(rawQuery, "contact name")
        val escaped = query
            .replace("\\", "\\\\")
            .replace("%", "\\%")
            .replace("_", "\\_")
        val selection =
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ? ESCAPE '\\'"
        return mapOf(
            "ok" to true,
            "contacts" to queryContacts(
                context,
                selection = selection,
                selectionArgs = arrayOf("%$escaped%"),
                limit = MAX_CONTACTS,
            ),
        )
    }

    /**
     * Returns device contacts to the Flutter layer for on-device phonetic and
     * fuzzy name matching. The data is read only after Contacts permission is
     * granted, stays inside the app process, and is never uploaded.
     */
    fun listContacts(context: Context): Map<String, Any?> {
        ensureContactsPermission(context)
        return mapOf(
            "ok" to true,
            "contacts" to queryContacts(
                context,
                selection = null,
                selectionArgs = null,
                limit = MAX_LIST_CONTACTS,
            ),
        )
    }

    private fun ensureContactsPermission(context: Context) {
        if (context.checkSelfPermission(Manifest.permission.READ_CONTACTS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw DeviceActionException(
                "contacts_permission",
                "Contacts permission is needed to look up contacts.",
            )
        }
    }

    private fun queryContacts(
        context: Context,
        selection: String?,
        selectionArgs: Array<String>?,
        limit: Int,
    ): List<Map<String, Any?>> {
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.TYPE,
            ContactsContract.CommonDataKinds.Phone.LABEL,
        )
        val sortOrder =
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} COLLATE NOCASE ASC"
        val results = mutableListOf<Map<String, Any?>>()
        val seen = HashSet<String>()
        try {
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                projection,
                selection,
                selectionArgs,
                sortOrder,
            )?.use { cursor ->
                val idIndex = cursor.getColumnIndexOrThrow(
                    ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                )
                val nameIndex = cursor.getColumnIndexOrThrow(
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                )
                val numberIndex = cursor.getColumnIndexOrThrow(
                    ContactsContract.CommonDataKinds.Phone.NUMBER,
                )
                val typeIndex = cursor.getColumnIndexOrThrow(
                    ContactsContract.CommonDataKinds.Phone.TYPE,
                )
                val labelIndex = cursor.getColumnIndexOrThrow(
                    ContactsContract.CommonDataKinds.Phone.LABEL,
                )
                while (cursor.moveToNext() && results.size < limit) {
                    val contactId = cursor.getString(idIndex).orEmpty()
                    val name = cursor.getString(nameIndex)?.trim().orEmpty()
                    val number = cursor.getString(numberIndex)?.trim().orEmpty()
                    if (name.isBlank() || number.isBlank()) continue
                    // Collapse duplicate rows for the same contact + number.
                    val key = "$contactId|${number.replace(Regex("\\s+"), "")}"
                    if (!seen.add(key)) continue
                    val type = cursor.getInt(typeIndex)
                    val customLabel = cursor.getString(labelIndex)
                    val typeLabel = ContactsContract.CommonDataKinds.Phone
                        .getTypeLabel(context.resources, type, customLabel)
                        ?.toString()
                        ?.trim()
                        .orEmpty()
                    results.add(
                        mapOf(
                            "contactId" to contactId,
                            "name" to name,
                            "number" to number,
                            "label" to typeLabel,
                        ),
                    )
                }
            }
        } catch (_: SecurityException) {
            throw DeviceActionException(
                "contacts_permission",
                "Contacts permission is needed to look up contacts.",
            )
        } catch (_: Exception) {
            throw DeviceActionException(
                "contacts_unavailable",
                "I couldn't read contacts on this device.",
            )
        }
        return results
    }

    /**
     * Places the call through the system dialer when CALL_PHONE has been
     * granted, and otherwise opens the dialer with the number pre-filled so
     * the user can press call themselves.
     */
    fun dialNumber(context: Context, rawNumber: String): Map<String, Any?> {
        val number = rawNumber.trim()
        if (
            number.length !in 3..MAX_PHONE_LENGTH ||
            !PHONE_CHARS.matches(number) ||
            number.none { it.isDigit() }
        ) {
            throw DeviceActionException(
                "invalid_phone_number",
                "That phone number doesn't look valid.",
            )
        }
        val uri = Uri.fromParts("tel", number, null)
        val canPlaceCall = context.checkSelfPermission(Manifest.permission.CALL_PHONE) ==
            PackageManager.PERMISSION_GRANTED
        if (canPlaceCall) {
            val callIntent = Intent(Intent.ACTION_CALL, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            try {
                context.startActivity(callIntent)
                return mapOf("ok" to true, "placed" to true)
            } catch (_: SecurityException) {
                // Fall back to the dialer if the permission was revoked.
            } catch (_: ActivityNotFoundException) {
                // Fall back to the dialer if ACTION_CALL is unavailable.
            }
        }
        val dialIntent = Intent(Intent.ACTION_DIAL, uri).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            context.startActivity(dialIntent)
        } catch (_: ActivityNotFoundException) {
            throw DeviceActionException(
                "dialer_unavailable",
                "This device doesn't have a dialer app.",
            )
        } catch (_: SecurityException) {
            throw DeviceActionException(
                "dialer_unavailable",
                "Android did not allow opening the dialer.",
            )
        }
        return mapOf("ok" to true, "placed" to false)
    }

    fun openSystemSetting(context: Context, rawSetting: String): Map<String, Any?> {
        val key = rawSetting.trim().lowercase(Locale.ROOT)
        val action = SETTINGS_ACTIONS[key]
            ?: throw DeviceActionException(
                "unsupported_setting",
                "That settings screen isn't supported.",
            )
        val intent = Intent(action).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (key == "notifications") {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            }
        }
        try {
            context.startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            throw DeviceActionException(
                "setting_unavailable",
                "This device doesn't provide that settings screen.",
            )
        } catch (_: SecurityException) {
            throw DeviceActionException(
                "setting_unavailable",
                "Android did not allow opening that settings screen.",
            )
        }
        return mapOf("ok" to true, "setting" to key)
    }

    private fun resolveLauncherApp(context: Context, query: String): LauncherApp {
        val apps = launchableApps(context)
        val wanted = normalize(query)
        val exact = apps.filter {
            normalize(it.label) == wanted || it.packageName.equals(query, ignoreCase = true)
        }
        if (exact.size == 1) return exact.single()
        if (exact.size > 1) throw ambiguous(exact, query)

        val partial = apps.filter {
            val label = normalize(it.label)
            label.contains(wanted) || (wanted.length >= 3 && wanted.contains(label))
        }
        if (partial.size == 1) return partial.single()
        if (partial.size > 1) throw ambiguous(partial, query)
        throw DeviceActionException(
            "app_not_found",
            "I couldn't find an app named \"$query\" on this device.",
        )
    }

    private fun launchableApps(context: Context): List<LauncherApp> {
        val launcher = context.getSystemService(Context.LAUNCHER_APPS_SERVICE) as? LauncherApps
            ?: throw DeviceActionException(
                "launcher_unavailable",
                "Android didn't provide the app launcher service.",
            )
        val activities: List<LauncherActivityInfo> = try {
            launcher.getActivityList(null, Process.myUserHandle())
        } catch (_: SecurityException) {
            throw DeviceActionException(
                "launcher_permission",
                "Android did not allow listing installed apps.",
            )
        }
        return activities
            .filter { it.componentName.packageName != context.packageName }
            .groupBy { it.componentName.packageName }
            .mapNotNull { (packageName, entries) ->
                val first = entries.firstOrNull() ?: return@mapNotNull null
                val label = runCatching { first.label?.toString() }
                    .getOrNull()
                    ?.trim()
                    .orEmpty()
                    .ifBlank { packageName }
                LauncherApp(packageName, label, first.componentName)
            }
    }

    private fun ambiguous(matches: List<LauncherApp>, query: String): DeviceActionException {
        val labels = matches.map { it.label }.distinct().sorted()
        val names = if (labels.size == matches.size) {
            labels.take(5).joinToString(", ")
        } else {
            matches.take(5).joinToString(", ") { "${it.label} (${it.packageName})" }
        }
        return DeviceActionException(
            "app_ambiguous",
            "Multiple apps match \"$query\": $names. Please say the full app name.",
        )
    }

    private fun ensureUninstallable(context: Context, packageName: String, label: String) {
        if (packageName == context.packageName) {
            throw DeviceActionException(
                "app_not_uninstallable",
                "Taskflow can't uninstall itself.",
            )
        }
        val info = try {
            context.packageManager.getApplicationInfo(packageName, 0)
        } catch (_: PackageManager.NameNotFoundException) {
            throw DeviceActionException(
                "app_not_found",
                "$label is no longer installed.",
            )
        }
        if ((info.flags and ApplicationInfo.FLAG_SYSTEM) != 0) {
            throw DeviceActionException(
                "app_not_uninstallable",
                "$label is a system app and can't be uninstalled.",
            )
        }
    }

    private fun applicationLabel(context: Context, packageName: String): String {
        val info = try {
            context.packageManager.getApplicationInfo(packageName, 0)
        } catch (_: PackageManager.NameNotFoundException) {
            throw DeviceActionException(
                "app_not_found",
                "That app is no longer installed.",
            )
        }
        return runCatching { context.packageManager.getApplicationLabel(info).toString() }
            .getOrNull()
            ?.trim()
            .orEmpty()
            .ifBlank { packageName }
    }

    private fun validateName(value: String, label: String): String {
        val trimmed = value.trim()
        if (trimmed.isEmpty()) {
            throw DeviceActionException(
                "invalid_request",
                "Please tell me which $label you mean.",
            )
        }
        if (trimmed.length > MAX_NAME_LENGTH) {
            throw DeviceActionException(
                "invalid_request",
                "That $label is too long.",
            )
        }
        return trimmed
    }

    private fun normalize(value: String): String {
        return value
            .lowercase(Locale.ROOT)
            .replace(Regex("\\s+"), " ")
            .trim()
    }
}
