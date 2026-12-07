import java.math.BigInteger;
import java.security.*;
import java.security.interfaces.ECPublicKey;
import java.security.spec.*;
import java.util.Arrays;

/** JDK-only test harness. No Android or persistent private keys. */
public final class EnrollmentInteropFixture {
    private static String hex(byte[] b) { StringBuilder s = new StringBuilder(); for(byte x : b) s.append(String.format("%02x", x & 255)); return s.toString(); }
    private static byte[] unhex(String s) { if(!s.matches("(?:[0-9a-f]{2})+")) throw new IllegalArgumentException(); byte[] b = new byte[s.length()/2]; for(int i=0;i<b.length;i++) b[i]=(byte)Integer.parseInt(s.substring(2*i,2*i+2),16); return b; }
    private static String coord(BigInteger n) { String s=n.toString(16); if(s.length()>64 || n.signum()<0) throw new IllegalArgumentException(); return String.format("%64s",s).replace(' ','0'); }
    private static byte[] message(String[] a,String key) { return EnrollmentTranscript.encode(a[1],a[2],a[3],a[4],a[5],key); }
    public static void main(String[] a) throws Exception {
        if(a.length<6) throw new IllegalArgumentException();
        switch(a[0]) {
            case "transcript": if(a.length!=7) throw new IllegalArgumentException(); System.out.println(hex(message(a,a[6]))); break;
            case "sign": {
                if(a.length!=6) throw new IllegalArgumentException();
                KeyPairGenerator g=KeyPairGenerator.getInstance("EC");g.initialize(new ECGenParameterSpec("secp256r1"));KeyPair pair=g.generateKeyPair();
                ECPublicKey pub=(ECPublicKey)pair.getPublic();String k="04"+coord(pub.getW().getAffineX())+coord(pub.getW().getAffineY());
                Signature signer=Signature.getInstance("SHA256withECDSAinP1363Format");signer.initSign(pair.getPrivate());signer.update(message(a,k));
                System.out.println(k);System.out.println(hex(signer.sign()));break;
            }
            case "verify": {
                if(a.length!=8 || !a[7].matches("[0-9a-f]{128}")) throw new IllegalArgumentException();
                byte[] msg=message(a,a[6]), raw=unhex(a[6]);
                AlgorithmParameters p=AlgorithmParameters.getInstance("EC");p.init(new ECGenParameterSpec("secp256r1"));
                PublicKey pub=KeyFactory.getInstance("EC").generatePublic(new ECPublicKeySpec(new ECPoint(new BigInteger(1,Arrays.copyOfRange(raw,1,33)),new BigInteger(1,Arrays.copyOfRange(raw,33,65))),p.getParameterSpec(ECParameterSpec.class)));
                Signature verifier=Signature.getInstance("SHA256withECDSAinP1363Format");verifier.initVerify(pub);verifier.update(msg);System.out.println(verifier.verify(unhex(a[7])));break;
            }
            default:throw new IllegalArgumentException();
        }
    }
}
