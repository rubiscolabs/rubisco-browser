package dev.rubiscolabs.passkeys;

import android.app.Activity;
import android.os.Build;
import android.os.CancellationSignal;

import androidx.annotation.NonNull;
import androidx.credentials.CreateCredentialResponse;
import androidx.credentials.CreatePublicKeyCredentialRequest;
import androidx.credentials.CreatePublicKeyCredentialResponse;
import androidx.credentials.Credential;
import androidx.credentials.CredentialManager;
import androidx.credentials.CredentialManagerCallback;
import androidx.credentials.GetCredentialRequest;
import androidx.credentials.GetCredentialResponse;
import androidx.credentials.GetPublicKeyCredentialOption;
import androidx.credentials.PublicKeyCredential;
import androidx.credentials.exceptions.CreateCredentialException;
import androidx.credentials.exceptions.GetCredentialException;
import androidx.credentials.exceptions.domerrors.ConstraintError;
import androidx.credentials.exceptions.domerrors.DomError;
import androidx.credentials.exceptions.domerrors.InvalidStateError;
import androidx.credentials.exceptions.domerrors.NotSupportedError;
import androidx.credentials.exceptions.domerrors.SecurityError;
import androidx.credentials.exceptions.publickeycredential.CreatePublicKeyCredentialDomException;
import androidx.credentials.exceptions.publickeycredential.GetPublicKeyCredentialDomException;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Collections;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * Asks Credential Manager for passkeys on behalf of a website. A browser names
 * the website as the request's origin and gives the hash of the client data it
 * made, which the password manager signs on the browser's word. It does so only
 * for browsers it believes.
 */
public final class BirdPasskeysPlugin
        implements FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {

    private MethodChannel channel;
    private Activity activity;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {
        channel = new MethodChannel(binding.getBinaryMessenger(), "bird_passkeys");
        channel.setMethodCallHandler(this);
    }

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {
        channel.setMethodCallHandler(null);
        channel = null;
    }

    @Override
    public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
        activity = binding.getActivity();
    }

    @Override
    public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
        activity = binding.getActivity();
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
        activity = null;
    }

    @Override
    public void onDetachedFromActivity() {
        activity = null;
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        switch (call.method) {
            case "isAvailable":
                // Naming another origin is something Android has from version 14.
                result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE);
                return;
            case "create":
            case "get":
                break;
            default:
                result.notImplemented();
                return;
        }
        String origin = call.argument("origin");
        byte[] clientDataJson = call.argument("clientDataJson");
        String requestJson = call.argument("requestJson");
        Activity current = activity;
        if (current == null || origin == null || clientDataJson == null || requestJson == null) {
            result.error("NotAllowedError", "There is no screen to ask on.", null);
            return;
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            result.error("NotSupportedError", "Passkeys for websites need Android 14.", null);
            return;
        }
        byte[] clientDataHash;
        try {
            clientDataHash = MessageDigest.getInstance("SHA-256").digest(clientDataJson);
        } catch (NoSuchAlgorithmException error) {
            result.error("NotSupportedError", error.getMessage(), null);
            return;
        }
        try {
            if (call.method.equals("create")) {
                create(current, origin, clientDataHash, requestJson, result);
            } else {
                get(current, origin, clientDataHash, requestJson, result);
            }
        } catch (RuntimeException error) {
            result.error("NotAllowedError", error.getMessage(), null);
        }
    }

    private static void create(Activity activity, String origin, byte[] clientDataHash,
            String requestJson, MethodChannel.Result result) {
        CreatePublicKeyCredentialRequest request = new CreatePublicKeyCredentialRequest(
                requestJson, clientDataHash,
                /* preferImmediatelyAvailableCredentials= */ false,
                origin,
                /* isAutoSelectAllowed= */ false,
                /* isConditional= */ false);
        CredentialManager.create(activity).createCredentialAsync(
                activity, request, new CancellationSignal(), activity.getMainExecutor(),
                new CredentialManagerCallback<CreateCredentialResponse, CreateCredentialException>() {
                    @Override
                    public void onResult(CreateCredentialResponse response) {
                        if (response instanceof CreatePublicKeyCredentialResponse) {
                            result.success(((CreatePublicKeyCredentialResponse) response)
                                    .getRegistrationResponseJson());
                        } else {
                            result.error("NotAllowedError", "No passkey was made.", null);
                        }
                    }

                    @Override
                    public void onError(@NonNull CreateCredentialException error) {
                        DomError reason = error instanceof CreatePublicKeyCredentialDomException
                                ? ((CreatePublicKeyCredentialDomException) error).getDomError()
                                : null;
                        result.error(nameOf(reason), error.getMessage(), null);
                    }
                });
    }

    private static void get(Activity activity, String origin, byte[] clientDataHash,
            String requestJson, MethodChannel.Result result) {
        GetCredentialRequest request = new GetCredentialRequest.Builder()
                .addCredentialOption(new GetPublicKeyCredentialOption(
                        requestJson, clientDataHash, Collections.emptySet()))
                .setOrigin(origin)
                .build();
        CredentialManager.create(activity).getCredentialAsync(
                activity, request, new CancellationSignal(), activity.getMainExecutor(),
                new CredentialManagerCallback<GetCredentialResponse, GetCredentialException>() {
                    @Override
                    public void onResult(GetCredentialResponse response) {
                        Credential credential = response.getCredential();
                        if (credential instanceof PublicKeyCredential) {
                            result.success(((PublicKeyCredential) credential)
                                    .getAuthenticationResponseJson());
                        } else {
                            result.error("NotAllowedError", "No passkey was chosen.", null);
                        }
                    }

                    @Override
                    public void onError(@NonNull GetCredentialException error) {
                        DomError reason = error instanceof GetPublicKeyCredentialDomException
                                ? ((GetPublicKeyCredentialDomException) error).getDomError()
                                : null;
                        result.error(nameOf(reason), error.getMessage(), null);
                    }
                });
    }

    // The DOMException a page is to get. Told apart by type, since a release
    // build may rename the classes.
    private static String nameOf(DomError reason) {
        if (reason instanceof InvalidStateError) {
            return "InvalidStateError";
        }
        if (reason instanceof SecurityError) {
            return "SecurityError";
        }
        if (reason instanceof NotSupportedError) {
            return "NotSupportedError";
        }
        if (reason instanceof ConstraintError) {
            return "ConstraintError";
        }
        // Among them that the user said no, and that no password manager
        // believes this browser.
        return "NotAllowedError";
    }
}
