package uk.inoku.lifedrive.core

import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.json.JSONObject
import java.util.Base64

/**
 * Expands the compact device QR (`"t":"ldq"`) into the full device identity that
 * [LegacySession.install] already imports.
 *
 * A full identity QR is 113x113 modules because `signer_info` is a ~770 character Go
 * certificate that repeats the device ID and public key around constant type metadata.
 * The compact QR carries only what is unique (seed, the certificate's signature and
 * name); this rebuilds the same certificate bytes. [signerInfo] must stay identical to
 * `buildSignerInfo` in the installer (apps/lifedrive-installer-public/bin/lifedrive.js)
 * and to CompactIdentity in the iOS app.
 */
object CompactIdentity {
    private fun fromHex(text: String) = ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    private val certificatePrefix = fromHex("307f030101085369676e496e666f01ff80000102010c426173655369676e496e666f01ff8200010444617461010c0000002eff810301010c426173655369676e496e666f01ff82000101010e426173655369676e496e666f563101ff8400000065ff830301010e426173655369676e496e666f563101ff8400010601095369676e6174757265010a0001085369676e65724944010c00010a5369676e6572496e666f010a0001074b657954797065010c00010756657273696f6e0106000102504b010a000000")
    private val keyPrefix = fromHex("0b0c0008736f6469756d76322f7f0301010f536f6469756d4b657950616972563201ff80000101010d536f6469756d4b65795061697201ff8200000029ff810301010d536f6469756d4b65795061697201ff820001020102536b010a000102506b010a00000027ff80010220")
    private val bodyHead = fromHex("ff8001010140")
    private val afterID = fromHex("0208") + "sodiumv2".toByteArray() + fromHex("0101000001")

    /** Go gob unsigned integer: one byte below 128, else a byte-count marker and the big-endian value. */
    private fun gobUint(value: Int): ByteArray {
        if (value < 128) return byteArrayOf(value.toByte())
        val bytes = generateSequence(value) { it / 256 }.takeWhile { it > 0 }.map { (it % 256).toByte() }.toList().reversed().toByteArray()
        return byteArrayOf((256 - bytes.size).toByte()) + bytes
    }

    fun signerInfo(signature: ByteArray, uid: String, publicKey: ByteArray, name: String): String {
        val keyBlob = keyPrefix + publicKey + byteArrayOf(0, 0)
        val certificate = "CertPK=${b64(keyBlob)}==;CertPKID=$uid;name=$name;".toByteArray(Charsets.UTF_8)
        val body = bodyHead + signature + byteArrayOf(1, 27) + uid.toByteArray() + afterID + gobUint(certificate.size) + certificate + byteArrayOf(0)
        return Base64.getEncoder().encodeToString(certificatePrefix + gobUint(body.size) + body)
    }

    /** Returns [raw] unchanged unless it is a compact device QR. */
    fun expand(raw: JSONObject): JSONObject {
        if (raw.optString("t") != "ldq") return raw
        val seed = un64(raw.getString("s")); val signature = un64(raw.getString("g"))
        check(seed.size == 32 && signature.size == 64) { L("That is not a valid LifeDrive device identity.") }
        val public = Ed25519PrivateKeyParameters(seed, 0).generatePublicKey().encoded
        val uid = raw.getString("u")
        val expanded = obj("type" to "lifedrive-device-identity", "version" to 1, "key_type" to "sodiumv2", "app_id" to raw.getString("a"),
            "node_id" to raw.getString("n"), "uid" to uid, "label" to raw.getString("l"), "public_username" to raw.optString("o"),
            "public_key" to b64(public), "private_key" to b64(seed), "signer_info" to signerInfo(signature, uid, public, raw.getString("c")))
        seed.fill(0)
        return expanded
    }
}
