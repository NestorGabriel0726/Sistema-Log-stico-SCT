// R3.6-F4 I6 — server-side Android Key Attestation verifier (fail closed).
// Validation must never run on the attested device. Client claims are ignored.
// Extension OID 1.3.6.1.4.1.11129.2.1.17 is extracted ONLY from the validated
// certificate chain (first occurrence walking root→leaf), never from a detached
// client-supplied DER blob.
import {X509Certificate, createHash, createPublicKey} from 'node:crypto';
import {
  ATTESTATION_OID,
  SECURITY_LEVEL,
  VERIFIED_BOOT_STATE,
  unwrapExtensionOctet,
} from './attestation_asn1.mjs';
import {
  findFirstAttestationExtension,
  serialNumberHex,
  validateCertificateChain,
} from './attestation_x509.mjs';
import {
  AttestationChallengeStore,
  CHALLENGE_STORE_PERSISTENCE,
} from './attestation_challenge_store.mjs';
import {
  TransactionalAttestationChallengeStore,
} from './attestation_challenge_store_tx.mjs';

// Official Google Hardware Attestation roots from
// https://developer.android.com/privacy-and-security/security-key-attestation
// Current trust anchors (use both): RSA root + EC root (signs chains from 2026-02-01).
// Previously issued roots remain accepted for legacy devices.
// Fingerprints (SHA-256 of DER) documented in supabase/ci/push-pilot-r36f4.md.
const GOOGLE_ROOT_CURRENT_RSA = `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJAPHBcqaZ6vUdMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMjIwMzIwMTgwNzQ4WhcNNDIwMzE1MTgw
NzQ4WjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQB8cMqTllHc8U+qCrOlg3H7
174lmaCsbo/bJ0C17JEgMLb4kvrqsXZs01U3mB/qABg/1t5Pd5AORHARs1hhqGIC
W/nKMav574f9rZN4PC2ZlufGXb7sIdJpGiO9ctRhiLuYuly10JccUZGEHpHSYM2G
tkgYbZba6lsCPYAAP83cyDV+1aOkTf1RCp/lM0PKvmxYN10RYsK631jrleGdcdkx
oSK//mSQbgcWnmAEZrzHoF1/0gso1HZgIn0YLzVhLSA/iXCX4QT2h3J5z3znluKG
1nv8NQdxei2DIIhASWfu804CA96cQKTTlaae2fweqXjdN1/v2nqOhngNyz1361mF
mr4XmaKH/ItTwOe72NI9ZcwS1lVaCvsIkTDCEXdm9rCNPAY10iTunIHFXRh+7KPz
lHGewCq/8TOohBRn0/NNfh7uRslOSZ/xKbN9tMBtw37Z8d2vvnXq/YWdsm1+JLVw
n6yYD/yacNJBlwpddla8eaVMjsF6nBnIgQOf9zKSe06nSTqvgwUHosgOECZJZ1Eu
zbH4yswbt02tKtKEFhx+v+OTge/06V+jGsqTWLsfrOCNLuA8H++z+pUENmpqnnHo
vaI47gC+TNpkgYGkkBT6B/m/U01BuOBBTzhIlMEZq9qkDWuM2cA5kW5V3FJUcfHn
w1IdYIg2Wxg7yHcQZemFQg==
-----END CERTIFICATE-----`;

// EC root: begins signing attestation chains on 2026-02-01 (Android docs).
const GOOGLE_ROOT_2026_EC = `-----BEGIN CERTIFICATE-----
MIICIjCCAaigAwIBAgIRAISp0Cl7DrWK5/8OgN52BgUwCgYIKoZIzj0EAwMwUjEc
MBoGA1UEAwwTS2V5IEF0dGVzdGF0aW9uIENBMTEQMA4GA1UECwwHQW5kcm9pZDET
MBEGA1UECgwKR29vZ2xlIExMQzELMAkGA1UEBhMCVVMwHhcNMjUwNzE3MjIzMjE4
WhcNMzUwNzE1MjIzMjE4WjBSMRwwGgYDVQQDDBNLZXkgQXR0ZXN0YXRpb24gQ0Ex
MRAwDgYDVQQLDAdBbmRyb2lkMRMwEQYDVQQKDApHb29nbGUgTExDMQswCQYDVQQG
EwJVUzB2MBAGByqGSM49AgEGBSuBBAAiA2IABCPaI3FO3z5bBQo8cuiEas4HjqCt
G/mLFfRT0MsIssPBEEU5Cfbt6sH5yOAxqEi5QagpU1yX4HwnGb7OtBYpDTB57uH5
Eczm34A5FNijV3s0/f0UPl7zbJcTx6xwqMIRq6NCMEAwDwYDVR0TAQH/BAUwAwEB
/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFFIyuyz7RkOb3NaBqQ5lZuA0QepA
MAoGCCqGSM49BAMDA2gAMGUCMETfjPO/HwqReR2CS7p0ZWoD/LHs6hDi422opifH
EUaYLxwGlT9SLdjkVpz0UUOR5wIxAIoGyxGKRHVTpqpGRFiJtQEOOTp/+s1GcxeY
uR2zh/80lQyu9vAFCj6E4AXc+osmRg==
-----END CERTIFICATE-----`;

const GOOGLE_ROOT_PREV_2016 = `-----BEGIN CERTIFICATE-----
MIIFYDCCA0igAwIBAgIJAOj6GWMU0voYMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMTYwNTI2MTYyODUyWhcNMjYwNTI0MTYy
ODUyWjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaOBpjCBozAdBgNVHQ4EFgQUNmHhAHyIBQlRi0RsR/8aTMnqTxIwHwYD
VR0jBBgwFoAUNmHhAHyIBQlRi0RsR/8aTMnqTxIwDwYDVR0TAQH/BAUwAwEB/zAO
BgNVHQ8BAf8EBAMCAYYwQAYDVR0fBDkwNzA1oDOgMYYvaHR0cHM6Ly9hbmRyb2lk
Lmdvb2dsZWFwaXMuY29tL2F0dGVzdGF0aW9uL2NybC8wDQYJKoZIhvcNAQELBQAD
ggIBACDIw41L3KlXG0aMiS//cqrG+EShHUGo8HNsw30W1kJtjn6UBwRM6jnmiwfB
Pb8VA91chb2vssAtX2zbTvqBJ9+LBPGCdw/E53Rbf86qhxKaiAHOjpvAy5Y3m00m
qC0w/Zwvju1twb4vhLaJ5NkUJYsUS7rmJKHHBnETLi8GFqiEsqTWpG/6ibYCv7rY
DBJDcR9W62BW9jfIoBQcxUCUJouMPH25lLNcDc1ssqvC2v7iUgI9LeoM1sNovqPm
QUiG9rHli1vXxzCyaMTjwftkJLkf6724DFhuKug2jITV0QkXvaJWF4nUaHOTNA4u
JU9WDvZLI1j83A+/xnAJUucIv/zGJ1AMH2boHqF8CY16LpsYgBt6tKxxWH00XcyD
CdW2KlBCeqbQPcsFmWyWugxdcekhYsAWyoSf818NUsZdBWBaR/OukXrNLfkQ79Iy
ZohZbvabO/X+MVT3rriAoKc8oE2Uws6DF+60PV7/WIPjNvXySdqspImSN78mflxD
qwLqRBYkA3I75qppLGG9rp7UCdRjxMl8ZDBld+7yvHVgt1cVzJx9xnyGCC23Uaic
MDSXYrB4I4WHXPGjxhZuCuPBLTdOLU8YRvMYdEvYebWHMpvwGCF6bAx3JBpIeOQ1
wDB5y0USicV3YgYGmi+NZfhA4URSh77Yd6uuJOJENRaNVTzk
-----END CERTIFICATE-----`;

const GOOGLE_ROOT_PREV_2019 = `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJANUP8luj8tazMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMTkxMTIyMjAzNzU4WhcNMzQxMTE4MjAz
NzU4WjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQBOMaBc8oumXb2voc7XCWnu
XKhBBK3e2KMGz39t7lA3XXRe2ZLLAkLM5y3J7tURkf5a1SutfdOyXAmeE6SRo83U
h6WszodmMkxK5GM4JGrnt4pBisu5igXEydaW7qq2CdC6DOGjG+mEkN8/TA6p3cno
L/sPyz6evdjLlSeJ8rFBH6xWyIZCbrcpYEJzXaUOEaxxXxgYz5/cTiVKN2M1G2ok
QBUIYSY6bjEL4aUN5cfo7ogP3UvliEo3Eo0YgwuzR2v0KR6C1cZqZJSTnghIC/vA
D32KdNQ+c3N+vl2OTsUVMC1GiWkngNx1OO1+kXW+YTnnTUOtOIswUP/Vqd5SYgAI
mMAfY8U9/iIgkQj6T2W6FsScy94IN9fFhE1UtzmLoBIuUFsVXJMTz+Jucth+IqoW
Fua9v1R93/k98p41pjtFX+H8DslVgfP097vju4KDlqN64xV1grw3ZLl4CiOe/A91
oeLm2UHOq6wn3esB4r2EIQKb6jTVGu5sYCcdWpXr0AUVqcABPdgL+H7qJguBw09o
jm6xNIrw2OocrDKsudk/okr/AwqEyPKw9WnMlQgLIKw1rODG2NvU9oR3GVGdMkUB
ZutL8VuFkERQGt6vQ2OCw0sV47VMkuYbacK/xyZFiRcrPJPb41zgbQj9XAEyLKCH
ex0SdDrx+tWUDqG8At2JHA==
-----END CERTIFICATE-----`;

const GOOGLE_ROOT_PREV_2021 = `-----BEGIN CERTIFICATE-----
MIIFHDCCAwSgAwIBAgIJAMNrfES5rhgxMA0GCSqGSIb3DQEBCwUAMBsxGTAXBgNV
BAUTEGY5MjAwOWU4NTNiNmIwNDUwHhcNMjExMTE3MjMxMDQyWhcNMzYxMTEzMjMx
MDQyWjAbMRkwFwYDVQQFExBmOTIwMDllODUzYjZiMDQ1MIICIjANBgkqhkiG9w0B
AQEFAAOCAg8AMIICCgKCAgEAr7bHgiuxpwHsK7Qui8xUFmOr75gvMsd/dTEDDJdS
Sxtf6An7xyqpRR90PL2abxM1dEqlXnf2tqw1Ne4Xwl5jlRfdnJLmN0pTy/4lj4/7
tv0Sk3iiKkypnEUtR6WfMgH0QZfKHM1+di+y9TFRtv6y//0rb+T+W8a9nsNL/ggj
nar86461qO0rOs2cXjp3kOG1FEJ5MVmFmBGtnrKpa73XpXyTqRxB/M0n1n/W9nGq
C4FSYa04T6N5RIZGBN2z2MT5IKGbFlbC8UrW0DxW7AYImQQcHtGl/m00QLVWutHQ
oVJYnFPlXTcHYvASLu+RhhsbDmxMgJJ0mcDpvsC4PjvB+TxywElgS70vE0XmLD+O
JtvsBslHZvPBKCOdT0MS+tgSOIfga+z1Z1g7+DVagf7quvmag8jfPioyKvxnK/Eg
sTUVi2ghzq8wm27ud/mIM7AY2qEORR8Go3TVB4HzWQgpZrt3i5MIlCaY504LzSRi
igHCzAPlHws+W0rB5N+er5/2pJKnfBSDiCiFAVtCLOZ7gLiMm0jhO2B6tUXHI/+M
RPjy02i59lINMRRev56GKtcd9qO/0kUJWdZTdA2XoS82ixPvZtXQpUpuL12ab+9E
aDK8Z4RHJYYfCT3Q5vNAXaiWQ+8PTWm2QgBR/bkwSWc+NpUFgNPN9PvQi8WEg5Um
AGMCAwEAAaNjMGEwHQYDVR0OBBYEFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMB8GA1Ud
IwQYMBaAFDZh4QB8iAUJUYtEbEf/GkzJ6k8SMA8GA1UdEwEB/wQFMAMBAf8wDgYD
VR0PAQH/BAQDAgIEMA0GCSqGSIb3DQEBCwUAA4ICAQBTNNZe5cuf8oiq+jV0itTG
zWVhSTjOBEk2FQvh11J3o3lna0o7rd8RFHnN00q4hi6TapFhh4qaw/iG6Xg+xOan
63niLWIC5GOPFgPeYXM9+nBb3zZzC8ABypYuCusWCmt6Tn3+Pjbz3MTVhRGXuT/T
QH4KGFY4PhvzAyXwdjTOCXID+aHud4RLcSySr0Fq/L+R8TWalvM1wJJPhyRjqRCJ
erGtfBagiALzvhnmY7U1qFcS0NCnKjoO7oFedKdWlZz0YAfu3aGCJd4KHT0MsGiL
Zez9WP81xYSrKMNEsDK+zK5fVzw6jA7cxmpXcARTnmAuGUeI7VVDhDzKeVOctf3a
0qQLwC+d0+xrETZ4r2fRGNw2YEs2W8Qj6oDcfPvq9JySe7pJ6wcHnl5EZ0lwc4xH
7Y4Dx9RA1JlfooLMw3tOdJZH0enxPXaydfAD3YifeZpFaUzicHeLzVJLt9dvGB0b
HQLE4+EqKFgOZv2EoP686DQqbVS1u+9k0p2xbMA105TBIk7npraa8VM0fnrRKi7w
lZKwdH+aNAyhbXRW9xsnODJ+g8eF452zvbiKKngEKirK5LGieoXBX7tZ9D1GNBH2
Ob3bKOwwIWdEFle/YF/h6zWgdeoaNGDqVBrLr2+0DtWoiB1aDEjLWl9FmyIUyUm7
mD/vFDkzF+wm7cyWpQpCVQ==
-----END CERTIFICATE-----`;

export const GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM = Object.freeze([
  GOOGLE_ROOT_CURRENT_RSA,
  GOOGLE_ROOT_2026_EC,
  GOOGLE_ROOT_PREV_2016,
  GOOGLE_ROOT_PREV_2019,
  GOOGLE_ROOT_PREV_2021,
]);

export const GOOGLE_HARDWARE_ATTESTATION_ROOT_META = Object.freeze([
  {
    id: 'google-rsa-current',
    role: 'current',
    pem: GOOGLE_ROOT_CURRENT_RSA,
    source: 'https://developer.android.com/privacy-and-security/security-key-attestation',
    notes: 'Current RSA Google Hardware Attestation Root',
  },
  {
    id: 'google-ec-2026-02',
    role: 'current',
    pem: GOOGLE_ROOT_2026_EC,
    source: 'https://developer.android.com/privacy-and-security/security-key-attestation',
    notes: 'EC root; begins signing attestation chains on 2026-02-01',
  },
  {
    id: 'google-rsa-prev-2016',
    role: 'previously-issued',
    pem: GOOGLE_ROOT_PREV_2016,
    source: 'https://developer.android.com/privacy-and-security/security-key-attestation',
    notes: 'Previously issued root',
  },
  {
    id: 'google-rsa-prev-2019',
    role: 'previously-issued',
    pem: GOOGLE_ROOT_PREV_2019,
    source: 'https://developer.android.com/privacy-and-security/security-key-attestation',
    notes: 'Previously issued root',
  },
  {
    id: 'google-rsa-prev-2021',
    role: 'previously-issued',
    pem: GOOGLE_ROOT_PREV_2021,
    source: 'https://developer.android.com/privacy-and-security/security-key-attestation',
    notes: 'Previously issued root',
  },
]);

/**
 * Production acceptance remains blocked until later authorized increments provide
 * transactional challenge persistence and a live Google attestation CRL feed.
 * Process-local JSON durability is explicitly insufficient (C10).
 */
export const I6_PRODUCTION_ACCEPTANCE = Object.freeze({
  allowed: false,
  blockedReasons: Object.freeze([
    'I6_PRODUCTION_ACCEPTANCE gate closed until authorized production unlock',
    'live Google attestation CRL feed (android.googleapis.com/attestation/status) not wired',
    'physical hardware attestation / RootOfTrust homologation not in experimental I6 scope',
    // I8 provides transactional store APIs; production still requires this gate + CRL + HW.
  ]),
});

/**
 * I6 experimental contract: first trusted attestation extension MUST be on the
 * leaf certificate. Intermediate-only extensions do not attest the leaf key
 * (C9). Broader Android RKP/intermediate-first patterns are deferred.
 */
export const I6_ATTESTATION_EXTENSION_POLICY = Object.freeze({
  requireLeafExtension: true,
  reason:
    'SCT F3/I5 binds the application key to the leaf; an intermediate extension does not attest that leaf key',
});

function denied(reason) {
  const err = new Error(`ATTESTATION_DENIED: ${reason}`);
  err.code = 'ATTESTATION_DENIED';
  err.reason = reason;
  throw err;
}

function sha256(buf) {
  return createHash('sha256').update(buf).digest();
}

function normalizePem(pem) {
  const text = String(pem).replace(/\r\n/g, '\n').trim();
  if (!text.includes('BEGIN CERTIFICATE')) denied('pem');
  return `${text}\n`;
}

function certFromPem(pem) {
  try {
    return new X509Certificate(normalizePem(pem));
  } catch {
    denied('certificate parse');
  }
}

function fingerprintSha256(cert) {
  return createHash('sha256').update(cert.raw).digest('hex');
}

function spkiRawUncompressedP256(cert) {
  const key = cert.publicKey;
  let jwk;
  try {
    jwk = key.export({format: 'jwk'});
  } catch {
    const der = key.export({type: 'spki', format: 'der'});
    jwk = createPublicKey({key: der, format: 'der', type: 'spki'}).export({format: 'jwk'});
  }
  if (jwk.kty !== 'EC' || jwk.crv !== 'P-256' || !jwk.x || !jwk.y) denied('leaf key type');
  const x = Buffer.from(jwk.x, 'base64url');
  const y = Buffer.from(jwk.y, 'base64url');
  if (x.length !== 32 || y.length !== 32) denied('leaf key size');
  return Buffer.concat([Buffer.from([0x04]), x, y]);
}

function assertTrustAnchor(root, trustAnchorsPem) {
  if (!Array.isArray(trustAnchorsPem) || trustAnchorsPem.length < 1) denied('trust anchors');
  const rootFp = fingerprintSha256(root);
  const anchors = trustAnchorsPem.map((p) => fingerprintSha256(certFromPem(p)));
  if (!anchors.includes(rootFp)) denied('unknown trust anchor');
}

/**
 * Hardware-required crypto properties MUST come from teeEnforced when TEE/StrongBox
 * is claimed. SoftwareEnforced alone cannot satisfy them (C7).
 * Contradictory software vs tee values are rejected.
 */
export function mergeAuth(software, tee, {requireHardware}) {
  const sw = software || {};
  const hw = tee || {};
  const sameValue = (s, t) => {
    if (Array.isArray(s) && Array.isArray(t)) {
      return s.length === t.length && s.every((v, i) => v === t[i]);
    }
    if (Buffer.isBuffer(s) && Buffer.isBuffer(t)) return s.equals(t);
    if (s && t && typeof s === 'object' && typeof t === 'object') {
      return JSON.stringify(s) === JSON.stringify(t);
    }
    return s === t;
  };
  const pick = (name, hardwareRequired) => {
    const s = sw[name];
    const t = hw[name];
    const sSet = Array.isArray(s) ? s.length > 0 : s != null;
    const tSet = Array.isArray(t) ? t.length > 0 : t != null;
    if (sSet && tSet && !sameValue(s, t)) denied(`contradictory ${name}`);
    if (hardwareRequired) {
      if (!tSet) denied(`hardware ${name} required`);
      return t;
    }
    return tSet ? t : s;
  };

  const hwReq = Boolean(requireHardware);
  return {
    purposes: pick('purposes', hwReq),
    algorithm: pick('algorithm', hwReq),
    keySize: pick('keySize', hwReq),
    digests: pick('digests', hwReq),
    ecCurve: pick('ecCurve', hwReq),
    origin: pick('origin', hwReq),
    attestationApplicationId:
      hw.attestationApplicationId ?? sw.attestationApplicationId ?? null,
  };
}

function assertProductionRevocationPolicy(input, now) {
  if (!input.revocation || typeof input.revocation !== 'object') {
    denied('revocation required');
  }
  if (input.revocation.available !== true) denied('revocation unavailable');
  if (input.revocation.fresh !== true) denied('revocation stale');
  const fetchedAt = input.revocation.fetchedAt
    ? new Date(input.revocation.fetchedAt).getTime()
    : NaN;
  if (!Number.isFinite(fetchedAt)) denied('revocation fetchedAt');
  const maxAgeMs = Number(input.revocation.maxAgeMs ?? 24 * 3600 * 1000);
  const t = now instanceof Date ? now.getTime() : Number(now);
  if (!Number.isFinite(t)) denied('server clock');
  if (t - fetchedAt > maxAgeMs) denied('revocation stale');
}

function assertRevocation(certs, input, mode) {
  const now = input.now ?? new Date();
  if (mode === 'production') {
    assertProductionRevocationPolicy(input, now);
  }
  const revoked = new Set(
    [...(input.revocation?.revokedSerialHex ?? input.revokedSerialHex ?? [])].map((s) => {
      const raw = String(s).toLowerCase().replace(/^0x/, '');
      if (!/^[0-9a-f]+$/.test(raw)) denied('ambiguous revoked serial');
      return raw.replace(/^0+/, '') || '0';
    }),
  );
  for (const c of certs) {
    const serial = serialNumberHex(c);
    if (revoked.has(serial)) denied('revoked certificate');
  }
}

/**
 * RootOfTrust policy (C12). Experimental Software may omit RoT.
 * Hardware-claimed / production paths require teeEnforced.RootOfTrust with
 * deviceLocked=true and verifiedBootState=Verified. Missing/contradictory/
 * unlocked/unverified values fail closed. This is NOT physical HW homologation.
 */
export function assertRootOfTrustPolicy(description, {requireHardware, mode}) {
  const sw = description.softwareEnforced || {};
  const tee = description.teeEnforced || {};
  if (sw.rootOfTrust && tee.rootOfTrust) {
    const a = sw.rootOfTrust;
    const b = tee.rootOfTrust;
    if (
      a.deviceLocked !== b.deviceLocked ||
      a.verifiedBootState !== b.verifiedBootState ||
      !a.verifiedBootKey.equals(b.verifiedBootKey)
    ) {
      denied('contradictory rootOfTrust');
    }
  }
  if (sw.rootOfTrust && !tee.rootOfTrust) {
    // RoT claimed only in software is not hardware-backed.
    if (requireHardware || mode === 'production') denied('rootOfTrust not hardware-enforced');
  }
  if (!requireHardware && mode !== 'production') {
    // Experimental software: RoT optional.
    if (tee.rootOfTrust) {
      if (tee.rootOfTrust.verifiedBootState === VERIFIED_BOOT_STATE.Failed) {
        denied('verifiedBootState failed');
      }
    }
    return;
  }
  if (!tee.rootOfTrust) denied('rootOfTrust required');
  if (tee.rootOfTrust.deviceLocked !== true) denied('deviceUnlocked');
  if (tee.rootOfTrust.verifiedBootState !== VERIFIED_BOOT_STATE.Verified) {
    denied('verifiedBootState');
  }
  if (!tee.rootOfTrust.verifiedBootKey || tee.rootOfTrust.verifiedBootKey.length < 1) {
    denied('verifiedBootKey');
  }
  // Schema: verifiedBootHash required for attestationVersion >= 3.
  if (
    description.attestationVersion >= 3 &&
    (!tee.rootOfTrust.verifiedBootHash || tee.rootOfTrust.verifiedBootHash.length < 1)
  ) {
    denied('verifiedBootHash required');
  }
}

/**
 * @param {object} input
 * @param {'production'|'experimental'} input.mode
 * @param {string[]} input.chainPem leaf-first PEMs (extension MUST be inside chain)
 * @param {AttestationChallengeStore} input.challengeStore mandatory
 * @param {object} input.binding F3 identity binding (account/session/env/install/key)
 * @param {Buffer|Uint8Array} input.expectedChallenge
 * @param {Buffer|Uint8Array} input.expectedPublicKeyRaw 65-byte SEC1
 * @param {string} input.expectedPackageName
 * @param {Buffer|Uint8Array} input.expectedSigningCertDigest sha256 of app signing cert
 * @param {string[]} [input.trustAnchorsPem] required for experimental; production uses Google roots
 * @param {object} [input.revocation] required for production
 * @param {Date} [input.now]
 * @param {*} [input.extensionDer] FORBIDDEN — must not be supplied
 * @param {*} [input.consumedChallengeHex] FORBIDDEN — use challengeStore
 * @param {*} [input.bindingIndex] FORBIDDEN — use challengeStore pre-binding
 */
export function verifyAndroidKeyAttestation(input) {
  const mode = input.mode;
  if (mode !== 'production' && mode !== 'experimental') denied('mode');

  // C1: refuse detached extension contracts.
  if (input.extensionDer != null) denied('detached extensionDer forbidden');
  // C2: refuse silent empty Set replay bags.
  if (input.consumedChallengeHex != null) denied('consumedChallengeHex forbidden');
  // C3: refuse late bindingIndex association.
  if (input.bindingIndex != null) denied('bindingIndex forbidden');

  if (!(input.challengeStore instanceof AttestationChallengeStore)) {
    denied('challenge store required');
  }

  const trustAnchors =
    mode === 'production'
      ? GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM
      : input.trustAnchorsPem;
  if (mode === 'experimental') {
    if (!trustAnchors?.length) denied('experimental trust anchors required');
    const googleFps = new Set(
      GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM.map((p) => fingerprintSha256(certFromPem(p))),
    );
    for (const p of trustAnchors) {
      if (googleFps.has(fingerprintSha256(certFromPem(p)))) {
        denied('google root forbidden in experimental mode');
      }
    }
  }

  const minAtt =
    input.minAttestationSecurityLevel ??
    (mode === 'production' ? SECURITY_LEVEL.TrustedEnvironment : SECURITY_LEVEL.Software);
  const minKm =
    input.minKeymasterSecurityLevel ??
    (mode === 'production' ? SECURITY_LEVEL.TrustedEnvironment : SECURITY_LEVEL.Software);
  if (mode === 'production' && minAtt < SECURITY_LEVEL.TrustedEnvironment) {
    denied('production min attestation level');
  }
  if (mode === 'production' && minKm < SECURITY_LEVEL.TrustedEnvironment) {
    denied('production min keymaster level');
  }

  const now = input.now ?? new Date();
  // Production structural controls must be reachable without depending on an
  // earlier trust-anchor rejection (C5/C10 complementary validation).
  if (mode === 'production') {
    assertProductionRevocationPolicy(input, now);
    if (input.challengeStore.persistenceClass !== CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL) {
      denied('production challenge store not transactional');
    }
  }

  const challenge = Buffer.from(input.expectedChallenge ?? []);
  if (challenge.length < 16 || challenge.length > 128) denied('challenge length');
  const challengeHex = challenge.toString('hex');

  const expectedPub = Buffer.from(input.expectedPublicKeyRaw ?? []);
  if (expectedPub.length !== 65 || expectedPub[0] !== 0x04) denied('expected public key');

  const binding = {
    accountId: input.binding?.accountId ?? input.accountId,
    environmentId: input.binding?.environmentId ?? input.environmentId,
    installationId: input.binding?.installationId ?? input.installationId,
    sessionId: input.binding?.sessionId ?? input.sessionId,
    publicKeyHex: expectedPub.toString('hex'),
  };

  // Consume before trusting attestation contents (replay/unknown fail closed).
  // Sync path: memory / process-local / fixture transactional query.
  // Live Postgres (async query) must use verifyAndroidKeyAttestationAsync.
  input.challengeStore.consumeSync(challengeHex, binding, now);

  return finalizeAndroidKeyAttestation(input, {
    mode,
    challenge,
    challengeHex,
    expectedPub,
    binding,
    minAtt,
    minKm,
    trustAnchors,
    now,
  });
}

/**
 * Async verifier for transactional (Postgres) challenge stores.
 * Preserves I6 contracts: single-use consume, binding isolation, fail-closed crypto.
 */
export async function verifyAndroidKeyAttestationAsync(input) {
  const mode = input.mode;
  if (mode !== 'production' && mode !== 'experimental') denied('mode');
  if (input.extensionDer != null) denied('detached extensionDer forbidden');
  if (input.consumedChallengeHex != null) denied('consumedChallengeHex forbidden');
  if (input.bindingIndex != null) denied('bindingIndex forbidden');
  if (!(input.challengeStore instanceof AttestationChallengeStore)) {
    denied('challenge store required');
  }

  const trustAnchors =
    mode === 'production'
      ? GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM
      : input.trustAnchorsPem;
  if (mode === 'experimental') {
    if (!trustAnchors?.length) denied('experimental trust anchors required');
    const googleFps = new Set(
      GOOGLE_HARDWARE_ATTESTATION_ROOTS_PEM.map((p) => fingerprintSha256(certFromPem(p))),
    );
    for (const p of trustAnchors) {
      if (googleFps.has(fingerprintSha256(certFromPem(p)))) {
        denied('google root forbidden in experimental mode');
      }
    }
  }

  const minAtt =
    input.minAttestationSecurityLevel ??
    (mode === 'production' ? SECURITY_LEVEL.TrustedEnvironment : SECURITY_LEVEL.Software);
  const minKm =
    input.minKeymasterSecurityLevel ??
    (mode === 'production' ? SECURITY_LEVEL.TrustedEnvironment : SECURITY_LEVEL.Software);
  if (mode === 'production' && minAtt < SECURITY_LEVEL.TrustedEnvironment) {
    denied('production min attestation level');
  }
  if (mode === 'production' && minKm < SECURITY_LEVEL.TrustedEnvironment) {
    denied('production min keymaster level');
  }

  const now = input.now ?? new Date();
  if (mode === 'production') {
    assertProductionRevocationPolicy(input, now);
    if (input.challengeStore.persistenceClass !== CHALLENGE_STORE_PERSISTENCE.TRANSACTIONAL) {
      denied('production challenge store not transactional');
    }
  }

  const challenge = Buffer.from(input.expectedChallenge ?? []);
  if (challenge.length < 16 || challenge.length > 128) denied('challenge length');
  const challengeHex = challenge.toString('hex');
  const expectedPub = Buffer.from(input.expectedPublicKeyRaw ?? []);
  if (expectedPub.length !== 65 || expectedPub[0] !== 0x04) denied('expected public key');
  const binding = {
    accountId: input.binding?.accountId ?? input.accountId,
    environmentId: input.binding?.environmentId ?? input.environmentId,
    installationId: input.binding?.installationId ?? input.installationId,
    sessionId: input.binding?.sessionId ?? input.sessionId,
    publicKeyHex: expectedPub.toString('hex'),
  };

  await input.challengeStore.consumeAsync(challengeHex, binding, now);

  return finalizeAndroidKeyAttestation(input, {
    mode,
    challenge,
    challengeHex,
    expectedPub,
    binding,
    minAtt,
    minKm,
    trustAnchors,
    now,
  });
}

function finalizeAndroidKeyAttestation(input, ctx) {
  const {mode, challenge, expectedPub, minAtt, minKm, trustAnchors, now} = ctx;

  const expectedPkg = input.expectedPackageName;
  if (!expectedPkg || typeof expectedPkg !== 'string') denied('package');
  const expectedSigDig = Buffer.from(input.expectedSigningCertDigest ?? []);
  if (expectedSigDig.length !== 32) denied('signing digest');

  const chainPem = input.chainPem;
  if (!Array.isArray(chainPem) || chainPem.length < 2) denied('chain');
  let certs;
  try {
    certs = validateCertificateChain(chainPem, {now});
  } catch (e) {
    denied(String(e.message || e).replace(/^ATTESTATION_X509_DENIED:\s*/, ''));
  }
  assertTrustAnchor(certs[certs.length - 1], trustAnchors);
  assertRevocation(certs, input, mode);

  const found = findFirstAttestationExtension(certs, ATTESTATION_OID);
  if (!found) denied('missing attestation extension');
  if (
    I6_ATTESTATION_EXTENSION_POLICY.requireLeafExtension &&
    found.certIndexFromLeaf !== 0
  ) {
    denied('attestation extension not on leaf');
  }
  let description;
  try {
    description = unwrapExtensionOctet(found.extensionValue);
  } catch (e) {
    denied(`malformed extension:${e.message}`);
  }

  if (!challenge.equals(description.attestationChallenge)) denied('challenge mismatch');
  if (description.attestationSecurityLevel < minAtt) denied('attestation security level');
  if (description.keymasterSecurityLevel < minKm) denied('keymaster security level');
  if (
    mode === 'experimental' &&
    description.attestationSecurityLevel >= SECURITY_LEVEL.TrustedEnvironment &&
    !input.allowElevatedExperimental
  ) {
    denied('experimental security elevation');
  }

  const requireHardware =
    description.attestationSecurityLevel >= SECURITY_LEVEL.TrustedEnvironment ||
    description.keymasterSecurityLevel >= SECURITY_LEVEL.TrustedEnvironment ||
    mode === 'production';
  assertRootOfTrustPolicy(description, {requireHardware, mode});
  const auth = mergeAuth(description.softwareEnforced, description.teeEnforced, {
    requireHardware,
  });
  if (!auth.purposes?.includes(2)) denied('purpose');
  if (auth.algorithm !== 3) denied('algorithm');
  if (auth.keySize !== 256) denied('key size');
  if (!auth.digests?.includes(4)) denied('digest');
  if (auth.ecCurve !== 1) denied('curve');
  if (auth.origin !== 0) denied('origin');
  if (!auth.attestationApplicationId) denied('application id');
  const pkg = auth.attestationApplicationId.packages[0].packageName;
  const dig = auth.attestationApplicationId.signatureDigests[0];
  if (pkg !== expectedPkg) denied('package mismatch');
  if (!dig.equals(expectedSigDig)) denied('signing certificate digest mismatch');

  const leafPub = spkiRawUncompressedP256(certs[0]);
  if (!leafPub.equals(expectedPub)) denied('public key mismatch');
  const extCertPub = spkiRawUncompressedP256(found.cert);
  if (!extCertPub.equals(leafPub) || !extCertPub.equals(expectedPub)) {
    denied('attested key binding');
  }

  if (mode === 'production') {
    if (I6_PRODUCTION_ACCEPTANCE.allowed !== true) {
      denied(
        `production acceptance blocked:${I6_PRODUCTION_ACCEPTANCE.blockedReasons.join(';')}`,
      );
    }
  }

  return Object.freeze({
    mode,
    attestationSecurityLevel: description.attestationSecurityLevel,
    keymasterSecurityLevel: description.keymasterSecurityLevel,
    packageName: pkg,
    publicKeyHash: sha256(leafPub).toString('hex'),
    challengeHash: sha256(challenge).toString('hex'),
    rootFingerprint: fingerprintSha256(certs[certs.length - 1]),
    extensionCertIndexFromLeaf: found.certIndexFromLeaf,
  });
}

export {
  SECURITY_LEVEL,
  VERIFIED_BOOT_STATE,
  ATTESTATION_OID,
  denied,
  certFromPem,
  fingerprintSha256,
  sha256,
  AttestationChallengeStore,
  TransactionalAttestationChallengeStore,
  CHALLENGE_STORE_PERSISTENCE,
  serialNumberHex,
};
