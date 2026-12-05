package io.github.m30w_m1x.omalink

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

class WizardAppWidgetProvider : AppWidgetProvider() {
    companion object {
        private const val PREFS_NAME = "omalink_widget_state"
        private const val KEY_SUMMARY = "summary"

        private fun makePending(context: Context, action: String, reqCode: Int): PendingIntent {
            // Target the non-exported WidgetActionReceiver so external apps cannot forge commands
            val intent = Intent(context, WidgetActionReceiver::class.java).apply {
                this.action = action
            }
            return PendingIntent.getBroadcast(
                context,
                reqCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        fun updateLiveSummary(context: Context, summary: String) {
            val clean = summary.trim().ifEmpty { "OMALINK" }
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_SUMMARY, clean)
                .apply()
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, WizardAppWidgetProvider::class.java))
            if (ids.isEmpty()) return
            for (id in ids) {
                mgr.updateAppWidget(id, buildViews(context, clean))
            }
        }

        private fun buildViews(context: Context, summary: String): RemoteViews {
            return RemoteViews(context.packageName, R.layout.wizard_widget).apply {
                setTextViewText(R.id.txt_widget_status, summary)
                setOnClickPendingIntent(
                    R.id.btn_play,
                    makePending(context, WidgetActionReceiver.ACTION_PLAY, 101),
                )
                setOnClickPendingIntent(
                    R.id.btn_mute,
                    makePending(context, WidgetActionReceiver.ACTION_MUTE, 102),
                )
                setOnClickPendingIntent(
                    R.id.btn_lock,
                    makePending(context, WidgetActionReceiver.ACTION_LOCK, 103),
                )
                setOnClickPendingIntent(
                    R.id.btn_sudo,
                    makePending(context, WidgetActionReceiver.ACTION_SUDO, 104),
                )
            }
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val summary = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_SUMMARY, "OMALINK") ?: "OMALINK"
        for (appWidgetId in appWidgetIds) {
            appWidgetManager.updateAppWidget(appWidgetId, buildViews(context, summary))
        }
    }
}
