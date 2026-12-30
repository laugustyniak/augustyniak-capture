package ai.augustyniak.capture

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * The "Capture" Quick Settings tile. A tap opens the app and toggles: Dart
 * decides whether that starts or stops, and both go through an activity because
 * a microphone foreground service cannot be started from the background.
 */
class QuickRecordTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        tile.state = if (CaptureForegroundService.isRunning) {
            Tile.STATE_ACTIVE
        } else {
            Tile.STATE_INACTIVE
        }
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        if (isLocked) unlockAndRun(::toggle) else toggle()
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun toggle() {
        val intent = Intent(this, QuickRecordActivity::class.java)
            .setAction(QuickRecordIntents.TOGGLE)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(
                PendingIntent.getActivity(
                    this,
                    0,
                    intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                ),
            )
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    companion object {
        /** Asks the system to redraw the tile after a take starts or ends. */
        fun refresh(context: Context) {
            requestListeningState(
                context,
                ComponentName(context, QuickRecordTileService::class.java),
            )
        }
    }
}
