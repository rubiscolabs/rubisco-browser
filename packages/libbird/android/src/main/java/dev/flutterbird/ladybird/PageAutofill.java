package dev.flutterbird.ladybird;

import android.app.Activity;
import android.content.Context;
import android.graphics.Rect;
import android.net.Uri;
import android.text.InputType;
import android.util.SparseArray;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewStructure;
import android.view.autofill.AutofillManager;
import android.view.autofill.AutofillValue;
import android.widget.FrameLayout;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Tells the system's autofill service, which is the password manager, about the
 * form a web page has the focus in, and passes on what it chooses to fill in.
 *
 * <p>A password manager finds the logins for a site by the web domain that a
 * view says its fields belong to, and tells a password field from the others by
 * the HTML it is given. Only a native view can say either, so this is one: it
 * draws nothing and takes no touches, and stands for the page's fields as
 * virtual children, the way browsers on Android do.
 */
final class PageAutofill implements MethodChannel.MethodCallHandler {

    private static final class Field {
        long elementId;
        String type = "text";
        String name = "";
        String htmlId = "";
        String autocomplete = "";
        String hint = "";
        String value = "";
        /** In pixels of the activity's content, where Flutter draws. */
        Rect bounds = new Rect();
    }

    private final MethodChannel channel;
    private Activity activity;
    private FieldsView view;

    /** The form in view, by the number each field has with the system. */
    private final LinkedHashMap<Integer, Field> fields = new LinkedHashMap<>();
    private final Map<Long, Integer> virtualIds = new HashMap<>();
    private int nextVirtualId = 1;
    private int focused = 0;
    private String origin = "";

    PageAutofill(BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "ladybird/autofill");
        channel.setMethodCallHandler(this);
    }

    void setActivity(Activity next) {
        if (view != null) {
            ViewGroup parent = (ViewGroup) view.getParent();
            if (parent != null) {
                parent.removeView(view);
            }
            view = null;
        }
        activity = next;
        forget();
    }

    void dispose() {
        setActivity(null);
        channel.setMethodCallHandler(null);
    }

    @Override
    public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "focus":
                focus(call);
                result.success(null);
                return;
            case "blur":
                blur();
                result.success(null);
                return;
            case "finish":
                finish(Boolean.TRUE.equals(call.argument("save")));
                result.success(null);
                return;
            default:
                result.notImplemented();
        }
    }

    private AutofillManager manager() {
        return activity == null ? null : activity.getSystemService(AutofillManager.class);
    }

    private FieldsView fieldsView() {
        if (view == null && activity != null) {
            view = new FieldsView(activity);
            ViewGroup content = activity.findViewById(android.R.id.content);
            content.addView(view, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }
        return view;
    }

    private void focus(MethodCall call) {
        AutofillManager manager = manager();
        if (manager == null || !manager.isEnabled()) {
            return;
        }
        String nextOrigin = string(call.argument("origin"));
        List<Map<String, Object>> reported = call.argument("fields");
        Number focusedElement = call.argument("focused");
        if (reported == null || focusedElement == null) {
            return;
        }
        FieldsView host = fieldsView();
        if (host == null) {
            return;
        }
        if (!nextOrigin.equals(origin)) {
            forget();
            origin = nextOrigin;
        }

        LinkedHashMap<Integer, Field> next = new LinkedHashMap<>();
        List<Integer> changed = new ArrayList<>();
        int nextFocused = 0;
        for (Map<String, Object> entry : reported) {
            Field field = new Field();
            field.elementId = ((Number) entry.get("id")).longValue();
            field.type = string(entry.get("type"));
            field.name = string(entry.get("name"));
            field.htmlId = string(entry.get("htmlId"));
            field.autocomplete = string(entry.get("autocomplete"));
            field.hint = string(entry.get("label"));
            if (field.hint.isEmpty()) {
                field.hint = string(entry.get("placeholder"));
            }
            field.value = string(entry.get("value"));
            int left = number(entry.get("left"));
            int top = number(entry.get("top"));
            field.bounds = new Rect(left, top,
                    left + number(entry.get("width")), top + number(entry.get("height")));

            Integer virtualId = virtualIds.get(field.elementId);
            if (virtualId == null) {
                virtualId = nextVirtualId++;
                virtualIds.put(field.elementId, virtualId);
            }
            Field before = fields.get(virtualId);
            if (before != null && !before.value.equals(field.value)) {
                changed.add(virtualId);
            }
            next.put(virtualId, field);
            if (field.elementId == focusedElement.longValue()) {
                nextFocused = virtualId;
            }
        }
        fields.clear();
        fields.putAll(next);

        for (int virtualId : changed) {
            manager.notifyValueChanged(host, virtualId,
                    AutofillValue.forText(fields.get(virtualId).value));
        }
        if (nextFocused != focused) {
            if (focused != 0) {
                manager.notifyViewExited(host, focused);
            }
            focused = nextFocused;
            if (focused != 0) {
                manager.notifyViewEntered(host, focused, onScreen(host, fields.get(focused).bounds));
            }
        }
    }

    private void blur() {
        AutofillManager manager = manager();
        if (manager != null && view != null && focused != 0) {
            manager.notifyViewExited(view, focused);
        }
        focused = 0;
    }

    /** The page was left. With {@code save}, the password manager may offer to keep what was typed. */
    private void finish(boolean save) {
        AutofillManager manager = manager();
        if (manager != null && !fields.isEmpty()) {
            if (save) {
                manager.commit();
            } else {
                manager.cancel();
            }
        }
        forget();
    }

    private void forget() {
        fields.clear();
        virtualIds.clear();
        focused = 0;
        origin = "";
    }

    private static Rect onScreen(View host, Rect bounds) {
        int[] location = new int[2];
        host.getLocationOnScreen(location);
        Rect rect = new Rect(bounds);
        rect.offset(location[0], location[1]);
        return rect;
    }

    private static String string(Object value) {
        return value instanceof String ? (String) value : "";
    }

    private static int number(Object value) {
        return value instanceof Number ? ((Number) value).intValue() : 0;
    }

    /** The autofill hint a field asks for, or null where it says nothing a hint covers. */
    private static String hintFor(Field field) {
        String[] tokens = field.autocomplete.toLowerCase(Locale.ROOT).trim().split("\\s+");
        // The last token names what the field holds; ones before it say whose.
        for (int i = tokens.length - 1; i >= 0; i--) {
            switch (tokens[i]) {
                case "username":
                    return View.AUTOFILL_HINT_USERNAME;
                case "current-password":
                    return View.AUTOFILL_HINT_PASSWORD;
                case "new-password":
                    return "newPassword";
                case "email":
                    return View.AUTOFILL_HINT_EMAIL_ADDRESS;
                case "one-time-code":
                    return "smsOTPCode";
                case "name":
                    return View.AUTOFILL_HINT_NAME;
                case "tel":
                    return View.AUTOFILL_HINT_PHONE;
                case "postal-code":
                    return View.AUTOFILL_HINT_POSTAL_CODE;
                case "street-address":
                    return View.AUTOFILL_HINT_POSTAL_ADDRESS;
                case "cc-number":
                    return View.AUTOFILL_HINT_CREDIT_CARD_NUMBER;
                case "cc-csc":
                    return View.AUTOFILL_HINT_CREDIT_CARD_SECURITY_CODE;
                case "cc-exp":
                    return View.AUTOFILL_HINT_CREDIT_CARD_EXPIRATION_DATE;
                default:
                    break;
            }
        }
        if (field.type.equals("password")) {
            return View.AUTOFILL_HINT_PASSWORD;
        }
        if (field.type.equals("email")) {
            return View.AUTOFILL_HINT_EMAIL_ADDRESS;
        }
        return null;
    }

    private static int inputTypeFor(Field field) {
        switch (field.type) {
            case "password":
                return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD;
            case "email":
                return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS;
            case "tel":
                return InputType.TYPE_CLASS_PHONE;
            case "number":
                return InputType.TYPE_CLASS_NUMBER;
            case "url":
                return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI;
            default:
                return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_WEB_EDIT_TEXT;
        }
    }

    private final class FieldsView extends View {

        FieldsView(Context context) {
            super(context);
            setWillNotDraw(true);
            setClickable(false);
            setFocusable(false);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
            setImportantForAutofill(IMPORTANT_FOR_AUTOFILL_YES);
        }

        @Override
        public void onProvideAutofillVirtualStructure(ViewStructure structure, int flags) {
            if (fields.isEmpty()) {
                return;
            }
            Uri uri = Uri.parse(origin);
            String domain = uri.getHost();
            if (domain == null || domain.isEmpty()) {
                return;
            }
            int index = structure.addChildCount(fields.size());
            for (Map.Entry<Integer, Field> entry : fields.entrySet()) {
                Field field = entry.getValue();
                ViewStructure child = structure.newChild(index++);
                child.setAutofillId(structure.getAutofillId(), entry.getKey());
                child.setId(entry.getKey(), null, null, null);
                child.setClassName("android.widget.EditText");
                child.setWebDomain(domain);
                child.setAutofillType(AUTOFILL_TYPE_TEXT);
                child.setAutofillValue(AutofillValue.forText(field.value));
                child.setInputType(inputTypeFor(field));
                String hint = hintFor(field);
                if (hint != null) {
                    child.setAutofillHints(new String[] {hint});
                }
                child.setHint(field.hint);

                ViewStructure.HtmlInfo.Builder html = child.newHtmlInfoBuilder("input");
                html.addAttribute("type", field.type);
                if (!field.name.isEmpty()) {
                    html.addAttribute("name", field.name);
                }
                if (!field.htmlId.isEmpty()) {
                    html.addAttribute("id", field.htmlId);
                }
                if (!field.autocomplete.isEmpty()) {
                    html.addAttribute("autocomplete", field.autocomplete);
                }
                child.setHtmlInfo(html.build());

                child.setDimens(field.bounds.left, field.bounds.top, 0, 0,
                        field.bounds.width(), field.bounds.height());
                child.setVisibility(VISIBLE);
                child.setEnabled(true);
                child.setFocusable(true);
                child.setFocused(entry.getKey() == focused);
            }
        }

        @Override
        public void autofill(SparseArray<AutofillValue> values) {
            Map<Long, String> chosen = new HashMap<>();
            for (int i = 0; i < values.size(); i++) {
                Field field = fields.get(values.keyAt(i));
                AutofillValue value = values.valueAt(i);
                if (field != null && value != null && value.isText()) {
                    chosen.put(field.elementId, value.getTextValue().toString());
                }
            }
            if (!chosen.isEmpty()) {
                channel.invokeMethod("fill", chosen);
            }
        }
    }
}
