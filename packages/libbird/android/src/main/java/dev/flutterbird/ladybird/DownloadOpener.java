package dev.flutterbird.ladybird;

import android.app.DownloadManager;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.media.MediaScannerConnection;
import android.util.Log;

/** Opens a downloaded file in whichever app takes its kind. */
final class DownloadOpener {
    private DownloadOpener() {
    }

    static void open(Context context, String path) {
        // Another app cannot be handed a path, only an address in the media
        // store, which scanning the file gives.
        MediaScannerConnection.scanFile(context, new String[] {path}, null, (scanned, uri) -> {
            if (uri != null) {
                Intent view = new Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, context.getContentResolver().getType(uri))
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
                if (start(context, view)) {
                    return;
                }
            }
            // No app takes it, so show where it is.
            start(context, new Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        });
    }

    private static boolean start(Context context, Intent intent) {
        try {
            context.startActivity(intent);
            return true;
        } catch (ActivityNotFoundException exception) {
            Log.w("Ladybird", "Nothing to open a download with", exception);
            return false;
        }
    }
}
