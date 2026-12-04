package dev.justin.aether

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter

/**
 * Why the app's last process ended, read back on the next launch.
 *
 * A TV that crashes the app cannot hand over logcat without developer
 * settings. Android keeps its own record of every process death (API 30+):
 * crash, native crash, killed for memory, frozen. This reads the newest one,
 * plus the stack trace of a Java-level crash, which a handler installed at
 * startup writes to a file before the process dies.
 */
object CrashReport {
    private const val JAVA_CRASH_FILE = "last_java_crash.txt"

    /** Saves any uncaught Java/Kotlin exception's stack trace, then lets the
     *  normal crash proceed. */
    fun installJavaCrashRecorder(context: Context) {
        val appContext = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                val trace = StringWriter().also { error.printStackTrace(PrintWriter(it)) }
                File(appContext.filesDir, JAVA_CRASH_FILE).writeText(
                    "thread=${thread.name} at=${System.currentTimeMillis()}\n$trace",
                )
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, error)
        }
    }

    /** The newest recorded exit, as plain values for the method channel. */
    fun lastExit(context: Context): Map<String, Any?> {
        val out = mutableMapOf<String, Any?>(
            "sdk" to Build.VERSION.SDK_INT,
            "device" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "abis" to Build.SUPPORTED_ABIS.joinToString(","),
        )
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val mem = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        out["ramMb"] = mem.totalMem / (1024 * 1024)
        out["heapClassMb"] = am.memoryClass
        out["lowRamDevice"] = am.isLowRamDevice

        val javaFile = File(context.filesDir, JAVA_CRASH_FILE)
        if (javaFile.exists()) {
            out["javaCrash"] = javaFile.readText().take(4000)
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return out
        val info = am.getHistoricalProcessExitReasons(context.packageName, 0, 1)
            .firstOrNull() ?: return out
        out["timestamp"] = info.timestamp
        out["reason"] = reasonName(info.reason)
        out["status"] = info.status
        out["description"] = info.description
        out["pssKb"] = info.pss
        out["rssKb"] = info.rss
        out["importance"] = info.importance
        // A native crash's trace is a binary tombstone; its readable strings
        // (library and function names, signal, abort message) are what tell
        // which component died. An ANR's trace is plain text.
        try {
            info.traceInputStream?.use { stream ->
                val bytes = stream.readBytes()
                out["trace"] = if (info.reason == ApplicationExitInfo.REASON_ANR) {
                    String(bytes).take(6000)
                } else {
                    readableStrings(bytes).take(6000)
                }
            }
        } catch (_: Throwable) {
        }
        return out
    }

    /** Clears the saved Java trace once Dart has shown it. */
    fun clearJavaCrash(context: Context) {
        File(context.filesDir, JAVA_CRASH_FILE).delete()
    }

    private fun readableStrings(bytes: ByteArray): String {
        val runs = mutableListOf<String>()
        val current = StringBuilder()
        for (b in bytes) {
            val c = b.toInt() and 0xFF
            if (c in 0x20..0x7E) {
                current.append(c.toChar())
            } else {
                if (current.length >= 5) runs.add(current.toString())
                current.setLength(0)
            }
        }
        if (current.length >= 5) runs.add(current.toString())
        return runs.distinct().joinToString("\n")
    }

    @androidx.annotation.RequiresApi(Build.VERSION_CODES.R)
    private fun reasonName(reason: Int): String = when (reason) {
        ApplicationExitInfo.REASON_ANR -> "ANR (froze)"
        ApplicationExitInfo.REASON_CRASH -> "CRASH (Java)"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "CRASH_NATIVE"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "LOW_MEMORY (killed)"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "EXCESSIVE_RESOURCE_USAGE"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "INITIALIZATION_FAILURE"
        ApplicationExitInfo.REASON_SIGNALED -> "SIGNALED"
        ApplicationExitInfo.REASON_EXIT_SELF -> "EXIT_SELF"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "USER_REQUESTED"
        ApplicationExitInfo.REASON_USER_STOPPED -> "USER_STOPPED"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "DEPENDENCY_DIED"
        ApplicationExitInfo.REASON_PERMISSION_CHANGE -> "PERMISSION_CHANGE"
        ApplicationExitInfo.REASON_OTHER -> "OTHER"
        else -> "UNKNOWN($reason)"
    }
}
