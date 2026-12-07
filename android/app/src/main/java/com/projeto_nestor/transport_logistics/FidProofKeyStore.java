package com.projeto_nestor.transport_logistics;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.interfaces.ECPublicKey;
import java.security.spec.ECGenParameterSpec;
import java.util.Arrays;
import java.util.UUID;
import org.json.JSONArray;
import org.json.JSONObject;
import android.util.Base64;
import java.security.cert.Certificate;

// F4 preflight only. No Flutter channel, networking, provider, or automatic enrollment.
final class FidProofKeyStore {
    private static final Object LOCK = new Object();
    private static final String PREFIX = "sct.fid.v1.";
    private static final BigInteger ORDER = new BigInteger(
        "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551", 16);
    private final SharedPreferences ledger;

    FidProofKeyStore(Context context) {
        ledger = context.getApplicationContext().getSharedPreferences("sct_fid_key_ledger_v1", Context.MODE_PRIVATE);
    }
    private static IllegalStateException denied() { return new IllegalStateException("FID_KEY_DENIED"); }
    private static void require(boolean ok) { if (!ok) throw denied(); }
    private static boolean matches(String s, String regex) { return s != null && s.matches(regex); }
    private static String uuid(String s) {
        require(matches(s, "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"));
        return s;
    }
    static String alias(String installation) { return PREFIX + uuid(installation); }
    private static KeyStore store() throws Exception {
        require(Build.VERSION.SDK_INT >= 23);
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        return ks;
    }
    static String hex(byte[] bytes) {
        final char[] digits = "0123456789abcdef".toCharArray();
        char[] result = new char[bytes.length * 2];
        for (int i=0;i<bytes.length;i++) {
            int b = bytes[i] & 255;
            result[2*i]=digits[b>>>4]; result[2*i+1]=digits[b&15];
        }
        return new String(result);
    }
    private static byte[] fixed(BigInteger v) {
        require(v.signum() >= 0 && v.bitLength() <= 256);
        byte[] raw=v.toByteArray(), out=new byte[32];
        int n=Math.min(32,raw.length);
        System.arraycopy(raw,raw.length-n,out,32-n,n);
        return out;
    }
    private static byte[] publicBytes(KeyStore ks,String alias) throws Exception {
        require(ks.getCertificate(alias)!=null);
        require(ks.getCertificate(alias).getPublicKey() instanceof ECPublicKey);
        ECPublicKey key=(ECPublicKey)ks.getCertificate(alias).getPublicKey();
        require(ORDER.equals(key.getParams().getOrder()) && key.getParams().getCurve().getField().getFieldSize()==256);
        byte[] out=new byte[65];out[0]=4;
        System.arraycopy(fixed(key.getW().getAffineX()),0,out,1,32);
        System.arraycopy(fixed(key.getW().getAffineY()),0,out,33,32);
        return out;
    }
    static String hash(byte[] data) throws Exception { return hex(MessageDigest.getInstance("SHA-256").digest(data)); }

    // Explicit new installation only. Reserve the ID before generating; no retry
    // with the same ID after failure, loss or revoke. No software key fallback.
    String create(String installation) {
        synchronized (LOCK) {
            try {
                String a=alias(installation);KeyStore ks=store();
                require(!ledger.contains(a) && !ks.containsAlias(a));
                require(ledger.edit().putString(a,"reserved").commit());
                KeyPairGenerator gen=KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC,"AndroidKeyStore");
                gen.initialize(new KeyGenParameterSpec.Builder(a,KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256).build());
                gen.generateKeyPair();
                byte[] pub=publicBytes(ks,a);
                require(ledger.edit().putString(a,hash(pub)).commit());
                return hex(pub);
            } catch(Exception e) { throw denied(); }
        }
    }

    // I14 preflight: reserve the actual installation alias before generation.
    // The key remains pending; signProof deliberately refuses its ledger value.
    // No channel, operational activation, provider or network is attached here.
    JSONObject createAttestedPending(String account, String environment, String session,
                                     String installation, byte[] issuedChallenge) {
        synchronized (LOCK) {
            String a = null;
            boolean reserved = false;
            try {
                require(Build.VERSION.SDK_INT >= 24);
                uuid(account); uuid(environment); uuid(session); uuid(installation);
                require(issuedChallenge != null && issuedChallenge.length == 32);
                byte[] challenge = issuedChallenge.clone();
                a = alias(installation);
                KeyStore ks = store();
                require(!ledger.contains(a) && !ks.containsAlias(a));
                require(ledger.edit().putString(a,"reserved").commit());
                reserved = true;
                KeyPairGenerator gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC,"AndroidKeyStore");
                gen.initialize(new KeyGenParameterSpec.Builder(a,KeyProperties.PURPOSE_SIGN)
                    .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .setAttestationChallenge(challenge).build());
                gen.generateKeyPair();
                byte[] pub = publicBytes(ks,a);
                String keyHex = hex(pub), nonce = hex(challenge);
                Certificate[] chain = ks.getCertificateChain(a);
                require(chain != null && chain.length >= 2 && chain.length <= 8);
                require(Arrays.equals(chain[0].getEncoded(),ks.getCertificate(a).getEncoded()));
                JSONArray chainDer = new JSONArray();
                for(Certificate cert : chain) {
                    byte[] der = cert.getEncoded();
                    require(der.length > 0 && der.length <= 16384);
                    chainDer.put(Base64.encodeToString(der,Base64.NO_WRAP));
                }
                require(ks.getKey(a,null) instanceof PrivateKey);
                PrivateKey key = (PrivateKey)ks.getKey(a,null);
                require(key.getEncoded() == null && key.getFormat() == null);
                // Canonical fixture transcript shared with the existing I14 server model.
                String message = "[\"SCT-I14-ENROLLMENT-FIXTURE-V1\",{\"accountId\":\"" + account
                    + "\",\"environmentId\":\"" + environment + "\",\"sessionId\":\"" + session
                    + "\",\"installationId\":\"" + installation + "\"},\"" + nonce + "\",\"" + keyHex + "\"]";
                Signature signer = Signature.getInstance("SHA256withECDSA");
                signer.initSign(key);
                signer.update(message.getBytes(StandardCharsets.UTF_8));
                String signatureHex = hex(derToRaw(signer.sign()));
                JSONObject out = new JSONObject()
                    .put("scope",new JSONObject().put("accountId",account).put("environmentId",environment)
                        .put("sessionId",session).put("installationId",installation))
                    .put("nonce",nonce).put("keyHex",keyHex).put("signatureHex",signatureHex)
                    .put("chainDer",chainDer).put("productionAcceptance",false)
                    .put("operationalAuthorization",false);
                require(ledger.edit().putString(a,"attested-pending:"+hash(pub)).commit());
                return out;
            } catch(Exception e) {
                // Never remove or replace an existing alias after a duplicate request.
                // A reserved ID remains burned even when generation or encoding fails.
                if(reserved && a != null) {
                    try { ledger.edit().putString(a,"revoked").commit(); } catch(Exception ignored) {}
                    try { store().deleteEntry(a); } catch(Exception ignored) {}
                }
                throw denied();
            }
        }
    }

    // I6 probe only: disposable attested key. Never promotes emulator/Software
    // chains to production trust. Caller must still verify on a trusted server.
    static String probeAttestation(byte[] challenge) {
        require(challenge != null && challenge.length >= 16 && challenge.length <= 128);
        require(Build.VERSION.SDK_INT >= 24);
        String a = PREFIX + "attest.probe." + UUID.randomUUID();
        try {
            KeyStore ks = store();
            KeyPairGenerator gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore");
            KeyGenParameterSpec.Builder b = new KeyGenParameterSpec.Builder(a, KeyProperties.PURPOSE_SIGN)
                .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setAttestationChallenge(challenge);
            gen.initialize(b.build());
            gen.generateKeyPair();
            java.security.cert.Certificate[] chain = ks.getCertificateChain(a);
            require(chain != null && chain.length >= 1);
            // Emulator/AVD chains are typically software-rooted and are NOT Google
            // Hardware Attestation roots. Report chain depth only; server policy decides.
            String subject = String.valueOf(chain[chain.length - 1].toString());
            boolean looksGoogle = subject.contains("f92009e853b6b045") || subject.contains("Google");
            ks.deleteEntry(a);
            return "chain=" + chain.length + ";google_root_hint=" + looksGoogle;
        } catch (Exception e) {
            try { store().deleteEntry(a); } catch (Exception ignored) {}
            return "unavailable:" + e.getClass().getSimpleName();
        }
    }
    // Revocation is local and irreversible for this installation ID while app
    // data persists. Server scope revocation is a separate required operation.
    void revoke(String installation) {
        synchronized(LOCK) {
            try {
                String a=alias(installation);
                require(ledger.edit().putString(a,"revoked").commit());
                KeyStore ks=store();ks.deleteEntry(a);require(!ks.containsAlias(a));
            } catch(Exception e) { throw denied(); }
        }
    }
    private static byte[] transcript(String scope,String session,String user,String environment,String device,
        long generation,long revision,String project,String app,String installation,String keyHash,
        String challenge,String fidHash,String nonce) {
        require(generation>=1 && generation<=9007199254740991L && revision>=0 && revision<=9007199254740991L);
        require(matches(project,"[a-z][a-z0-9-]{5,62}") && app!=null && app.length()<=200 &&
            matches(app,"[a-zA-Z][a-zA-Z0-9_]+(?:\\.[a-zA-Z][a-zA-Z0-9_]+)+"));
        require(matches(keyHash,"[0-9a-f]{64}") && matches(fidHash,"[0-9a-f]{64}") && matches(nonce,"[0-9a-f]{64}"));
        JSONArray a=new JSONArray();
        for(String s:new String[]{"SCT-FID-PROOF-v1",uuid(scope),uuid(session),uuid(user),uuid(environment),
            uuid(device),Long.toString(generation),Long.toString(revision),"FCM","ANDROID","FID",project,app,
            uuid(installation),keyHash,uuid(challenge),fidHash,"signature",nonce}) a.put(s);
        return a.toString().getBytes(StandardCharsets.UTF_8);
    }
    String signProof(String scope,String session,String user,String environment,String device,long generation,long revision,
        String project,String app,String installation,String expectedHash,String challenge,String fidHash,String nonce) {
        synchronized(LOCK) {
            try {
                String a=alias(installation);KeyStore ks=store();
                require(matches(expectedHash,"[0-9a-f]{64}") && expectedHash.equals(ledger.getString(a,null)));
                require(ks.containsAlias(a) && expectedHash.equals(hash(publicBytes(ks,a))));
                require(ks.getKey(a,null) instanceof PrivateKey);
                PrivateKey key=(PrivateKey)ks.getKey(a,null);
                Signature signer=Signature.getInstance("SHA256withECDSA");
                signer.initSign(key);
                signer.update(transcript(scope,session,user,environment,device,generation,revision,project,app,
                    installation,expectedHash,challenge,fidHash,nonce));
                return hex(derToRaw(signer.sign()));
            } catch(Exception e) { throw denied(); }
        }
    }
    // P-256 DER has short-form lengths only. Reject negative, redundant,
    // truncated, zero or out-of-range integers and trailing bytes.
    static byte[] derToRaw(byte[] der) {
        require(der!=null && der.length>=8 && der.length<=72 && der[0]==0x30 && (der[1]&255)==der.length-2);
        byte[] out=new byte[64];int p=2;
        for(int i=0;i<2;i++) {
            require(p+2<=der.length && der[p++]==2);
            int n=der[p++]&255;
            require(n>=1 && n<=33 && p+n<=der.length && (der[p]&128)==0);
            require(n==1 || der[p]!=0 || (der[p+1]&128)!=0);
            BigInteger v=new BigInteger(1,Arrays.copyOfRange(der,p,p+n));
            require(v.signum()>0 && v.compareTo(ORDER)<0);
            System.arraycopy(fixed(v),0,out,i*32,32);p+=n;
        }
        require(p==der.length);return out;
    }
}
