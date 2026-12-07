import java.nio.charset.StandardCharsets;
import java.util.regex.Pattern;

/** Fixture protocol codec only. Does not create or attest an Android key. */
public final class EnrollmentTranscript {
    private static final Pattern UUID = Pattern.compile("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}");
    private static final Pattern NONCE = Pattern.compile("[0-9a-f]{64}");
    private static final Pattern KEY = Pattern.compile("04[0-9a-f]{128}");
    private EnrollmentTranscript() {}
    private static String check(String value, Pattern pattern) {
        if (value == null || !pattern.matcher(value).matches()) throw new IllegalArgumentException("I14_ENROLLMENT_DENIED");
        return value;
    }
    public static byte[] encode(String account, String environment, String session, String installation, String nonce, String key) {
        // All fields use fixed ASCII alphabets: JSON escaping is not required.
        // Order is deliberately identical to enrollment.mjs identity().
        String message = "[\"SCT-I14-ENROLLMENT-FIXTURE-V1\",{\"accountId\":\"" + check(account, UUID)
            + "\",\"environmentId\":\"" + check(environment, UUID)
            + "\",\"sessionId\":\"" + check(session, UUID)
            + "\",\"installationId\":\"" + check(installation, UUID)
            + "\"},\"" + check(nonce, NONCE) + "\",\"" + check(key, KEY) + "\"]";
        return message.getBytes(StandardCharsets.UTF_8);
    }
}
