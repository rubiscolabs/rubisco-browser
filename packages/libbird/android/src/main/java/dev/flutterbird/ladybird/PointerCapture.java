package dev.flutterbird.ladybird;

import android.app.Activity;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.View;

import java.util.Arrays;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Takes the mouse for a page that has locked the pointer. Android calls this
 * pointer capture, and has it for a mouse or a touchpad: there is nothing to
 * capture on a screen that is only touched.
 */
final class PointerCapture implements MethodChannel.MethodCallHandler {

    private final MethodChannel channel;
    private Activity activity;
    private View captured;

    PointerCapture(BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "ladybird/pointer_lock");
        channel.setMethodCallHandler(this);
    }

    void setActivity(Activity next) {
        unlock();
        activity = next;
    }

    void dispose() {
        setActivity(null);
        channel.setMethodCallHandler(null);
    }

    @Override
    public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "lock":
                result.success(lock());
                return;
            case "unlock":
                unlock();
                result.success(null);
                return;
            default:
                result.notImplemented();
        }
    }

    private static boolean hasMouse() {
        for (int id : InputDevice.getDeviceIds()) {
            InputDevice device = InputDevice.getDevice(id);
            if (device != null && (device.supportsSource(InputDevice.SOURCE_MOUSE)
                    || device.supportsSource(InputDevice.SOURCE_TOUCHPAD))) {
                return true;
            }
        }
        return false;
    }

    private boolean lock() {
        if (activity == null || !hasMouse()) {
            return false;
        }
        View view = activity.findViewById(FlutterActivity.FLUTTER_VIEW_ID);
        if (view == null) {
            return false;
        }
        captured = view;
        view.setOnCapturedPointerListener(this::onCapturedPointer);
        view.requestFocus();
        view.requestPointerCapture();
        return true;
    }

    private void unlock() {
        if (captured == null) {
            return;
        }
        captured.releasePointerCapture();
        captured.setOnCapturedPointerListener(null);
        captured = null;
    }

    private boolean onCapturedPointer(View view, MotionEvent event) {
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_MOVE:
            case MotionEvent.ACTION_HOVER_MOVE: {
                // A captured mouse reports how far it moved, which a batch of moves adds up.
                int axisX = MotionEvent.AXIS_RELATIVE_X;
                int axisY = MotionEvent.AXIS_RELATIVE_Y;
                double x = event.getAxisValue(axisX);
                double y = event.getAxisValue(axisY);
                for (int i = 0; i < event.getHistorySize(); i++) {
                    x += event.getHistoricalAxisValue(axisX, i);
                    y += event.getHistoricalAxisValue(axisY, i);
                }
                if (x != 0 || y != 0) {
                    channel.invokeMethod("motion", Arrays.asList(x, y));
                }
                return true;
            }
            case MotionEvent.ACTION_BUTTON_PRESS:
            case MotionEvent.ACTION_BUTTON_RELEASE:
                // Android numbers the three main buttons as the engine does.
                channel.invokeMethod("button", Arrays.asList(event.getActionButton(),
                        event.getActionMasked() == MotionEvent.ACTION_BUTTON_PRESS));
                return true;
            default:
                return true;
        }
    }
}
