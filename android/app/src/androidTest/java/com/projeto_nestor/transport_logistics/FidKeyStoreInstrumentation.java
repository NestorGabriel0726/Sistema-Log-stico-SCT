package com.projeto_nestor.transport_logistics;
import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.UUID;
import org.json.JSONObject;
import org.json.JSONArray;

// Framework instrumentation, no new Android dependency.
public final class FidKeyStoreInstrumentation extends Instrumentation {
    private static final String S="00000000-0000-4000-8000-000000000001", SESSION="00000000-0000-4000-8000-000000000002",
        U="00000000-0000-4000-8000-000000000003", E="00000000-0000-4000-8000-000000000004",
        D="00000000-0000-4000-8000-000000000005", C="00000000-0000-4000-8000-000000000006";
    private static final String PROJECT="sct-f4-fixture", APP="com.sct.fixture", FID="c123456789012345678901";
    private static final String NONCE="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    private static void check(boolean ok) { if(!ok)throw new AssertionError("F4_KEYSTORE_ASSERTION"); }
    interface Action { void run() throws Exception; }
    private static void rejected(Action a) throws Exception {
        try { a.run(); } catch(IllegalStateException e) { check("FID_KEY_DENIED".equals(e.getMessage()));return; }
        throw new AssertionError("F4_KEYSTORE_UNEXPECTED_SUCCESS");
    }
    private static byte[] decode(String h) {
        byte[] out=new byte[h.length()/2];for(int i=0;i<out.length;i++)out[i]=(byte)Integer.parseInt(h.substring(i*2,i*2+2),16);
        return out;
    }
    private static String sign(FidProofKeyStore k,String install,String hash,String fidHash) {
        return k.signProof(S,SESSION,U,E,D,1,0,PROJECT,APP,install,hash,C,fidHash,NONCE);
    }
    private String i14Nonce;
    @Override public void onCreate(Bundle args) {
        super.onCreate(args);
        i14Nonce = args == null ? null : args.getString("sct_i14_nonce");
        start();
    }
    @Override public void onStart() {
        Bundle result=new Bundle();
        String stage="setup";
        try {
            Context ctx=getTargetContext();
            FidProofKeyStore k=new FidProofKeyStore(ctx);
            String i=UUID.randomUUID().toString(),j=UUID.randomUUID().toString();
            String h=FidProofKeyStore.hash(new JSONArray(new String[]{"SCT-FID-INDEX-v1","FCM",PROJECT,APP,FID}).toString().getBytes(StandardCharsets.UTF_8));
            stage="generate";
            String pub=k.create(i), hash=FidProofKeyStore.hash(decode(pub));
            KeyStore ks=KeyStore.getInstance("AndroidKeyStore");ks.load(null);
            check(ks.getKey(FidProofKeyStore.alias(i),null).getEncoded()==null);
            check(ks.getKey(FidProofKeyStore.alias(i),null).getFormat()==null);
            rejected(()->k.create(i));
            stage="sign";
            String sig=sign(k,i,hash,h);
            check(sig.length()==128 && pub.length()==130);
            FidProofKeyStore reopened=new FidProofKeyStore(ctx);
            check(sign(reopened,i,hash,h).length()==128);
            rejected(()->sign(k,i,"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",h));
            stage="loss";
            ks.deleteEntry(FidProofKeyStore.alias(i));
            rejected(()->sign(reopened,i,hash,h));rejected(()->reopened.create(i));
            String pub2=k.create(j), hash2=FidProofKeyStore.hash(decode(pub2));
            check(!pub.equals(pub2));rejected(()->sign(k,j,hash,h));
            String sig2=sign(k,j,hash2,h);
            stage="revoke";
            k.revoke(j);k.revoke(j);
            check(!ks.containsAlias(FidProofKeyStore.alias(j)));
            rejected(()->sign(new FidProofKeyStore(ctx),j,hash2,h));rejected(()->k.create(j));
            stage="der";
            check(FidProofKeyStore.derToRaw(decode("3006020101020101")).length==64);
            for(String bad:new String[]{"3006020100020101","3006020180020101","300702020001020101","300602010102010100","30060201010201"})rejected(()->FidProofKeyStore.derToRaw(decode(bad)));
            stage="i14-pending-attested-key";
            check(i14Nonce != null && i14Nonce.matches("[0-9a-f]{64}"));
            byte[] issued = decode(i14Nonce);
            String pending = UUID.randomUUID().toString();
            rejected(()->k.createAttestedPending(U,E,SESSION,pending,new byte[31]));
            JSONObject attested = k.createAttestedPending(U,E,SESSION,pending,issued);
            String pendingPub = attested.getString("keyHex");
            String pendingHash = FidProofKeyStore.hash(decode(pendingPub));
            check(attested.getString("nonce").equals(i14Nonce));
            check(!attested.getBoolean("productionAcceptance") && !attested.getBoolean("operationalAuthorization"));
            ks.load(null);
            check(ks.getKey(FidProofKeyStore.alias(pending),null).getEncoded()==null);
            check(ks.getKey(FidProofKeyStore.alias(pending),null).getFormat()==null);
            rejected(()->k.create(pending));
            rejected(()->k.createAttestedPending(U,E,SESSION,pending,issued));
            rejected(()->sign(new FidProofKeyStore(ctx),pending,pendingHash,h));
            check(ks.containsAlias(FidProofKeyStore.alias(pending)));
            k.revoke(pending);
            check(!ks.containsAlias(FidProofKeyStore.alias(pending)));
            rejected(()->k.createAttestedPending(U,E,SESSION,pending,issued));
            rejected(()->sign(k,pending,pendingHash,h));
            try(FileOutputStream file=ctx.openFileOutput("f4-i14-pending-vector.json",Context.MODE_PRIVATE)) {
                file.write(attested.toString().getBytes(StandardCharsets.UTF_8));
            }
            result.putString("sct_i14_pending","PASS");
            stage="fixture";
            JSONObject vector=new JSONObject().put("installation",i).put("publicKey",pub).put("signature",sig)
                .put("replacement",j).put("replacementPublicKey",pub2).put("replacementSignature",sig2);
            try(FileOutputStream f=ctx.openFileOutput("f4-keystore-vector.json",Context.MODE_PRIVATE)) {
                f.write(vector.toString().getBytes(StandardCharsets.UTF_8));
            }
            stage="attestation-probe";
            // I6: probe only. Emulator attestation is never production trust.
            byte[] challenge=new byte[32];
            for(int n=0;n<challenge.length;n++)challenge[n]=(byte)(n+1);
            String probe=FidProofKeyStore.probeAttestation(challenge);
            result.putString("sct_attestation_probe",probe);
            // Avoid the special "stream" result key: on API 35 it can surface the
            // PASS text without a durable INSTRUMENTATION_CODE line. Use normal
            // bundle fields so am instrument -w -r reports RESULT + CODE.
            result.putString("sct_keystore","PASS");
            result.putString(
                "sct_pass_marker",
                "PASS: R3.6-F4 AndroidKeyStore non-exportable key, loss, revoke, no silent regeneration");
            finish(Activity.RESULT_OK,result);
        }catch(Throwable e){
            result.putString("sct_keystore","FAIL");
            result.putString(
                "sct_fail_marker",
                "F4_KEYSTORE_FAILED stage="+stage+" type="+e.getClass().getSimpleName());
            finish(Activity.RESULT_CANCELED,result);
        }
    }
}
