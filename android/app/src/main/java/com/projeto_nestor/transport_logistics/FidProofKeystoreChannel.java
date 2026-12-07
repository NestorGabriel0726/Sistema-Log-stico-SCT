package com.projeto_nestor.transport_logistics;

import androidx.annotation.NonNull;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;

/**
 * I10: conditioned Flutter bridge to FidProofKeyStore.
 * No networking, Firebase, auto-enrollment, or push send.
 */
public final class FidProofKeystoreChannel implements MethodChannel.MethodCallHandler {
    public static final String CHANNEL = "sct.fid.keystore/v1";
    private final FidProofKeyStore store;

    private FidProofKeystoreChannel(FidProofKeyStore store) {
        this.store = store;
    }

    public static void register(@NonNull FlutterEngine engine, @NonNull android.content.Context context) {
        MethodChannel channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), CHANNEL);
        channel.setMethodCallHandler(new FidProofKeystoreChannel(new FidProofKeyStore(context)));
    }

    @Override
    public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
        try {
            switch (call.method) {
                case "ping":
                    result.success("ok");
                    return;
                case "create": {
                    String installation = call.argument("installationId");
                    result.success(store.create(installation));
                    return;
                }
                case "signProof": {
                    result.success(store.signProof(
                        call.argument("scopeId"),
                        call.argument("sessionId"),
                        call.argument("userId"),
                        call.argument("environmentId"),
                        call.argument("deviceId"),
                        ((Number) call.argument("generation")).longValue(),
                        ((Number) call.argument("revision")).longValue(),
                        call.argument("project"),
                        call.argument("app"),
                        call.argument("installationId"),
                        call.argument("keyHash"),
                        call.argument("challengeId"),
                        call.argument("fidHash"),
                        call.argument("nonce")));
                    return;
                }
                case "revoke": {
                    String installation = call.argument("installationId");
                    store.revoke(installation);
                    result.success(true);
                    return;
                }
                case "probeAttestation": {
                    String challengeHex = call.argument("challengeHex");
                    requireHex(challengeHex);
                    result.success(FidProofKeyStore.probeAttestation(unhex(challengeHex)));
                    return;
                }
                default:
                    result.notImplemented();
            }
        } catch (Exception e) {
            result.error("FID_KEY_DENIED", "FID_KEY_DENIED", null);
        }
    }

    private static void requireHex(String s) {
        if (s == null || !s.matches("[0-9a-f]+") || (s.length() % 2) != 0) {
            throw new IllegalStateException("FID_KEY_DENIED");
        }
    }

    private static byte[] unhex(String hex) {
        int n = hex.length() / 2;
        byte[] out = new byte[n];
        for (int i = 0; i < n; i++) {
            out[i] = (byte) Integer.parseInt(hex.substring(2 * i, 2 * i + 2), 16);
        }
        return out;
    }
}
