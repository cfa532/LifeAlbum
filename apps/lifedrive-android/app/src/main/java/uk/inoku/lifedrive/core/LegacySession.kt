package uk.inoku.lifedrive.core

import android.content.Context
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.json.JSONObject
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap

/** Compatibility with existing sodiumv2 owner identities, isolated from household credentials. */
object LegacySession {
    private data class Session(val sid: String, val at: Long)
    private val sessions = ConcurrentHashMap<String, Session>()
    private val mutex = Mutex()
    fun install(context: Context, raw: JSONObject): Credential {
        check(raw.optInt("version") == 1 && raw.optString("key_type") == "sodiumv2" && raw.optString("app_id") == APP_ID) { L("That is not a valid LifeDrive device identity.") }
        val uid = raw.getString("uid"); val node = raw.getString("node_id")
        check(uid.matches(Regex("[A-Za-z0-9_-]{27}")) && node.matches(Regex("[A-Za-z0-9_-]{27}"))) { L("Invalid identity or node ID") }
        val secret = un64(raw.getString("private_key")); check(secret.size == 32 || secret.size == 64)
        val seed = secret.copyOfRange(0, 32); val public = Ed25519PrivateKeyParameters(seed, 0).generatePublicKey().encoded
        check(public.contentEquals(un64(raw.getString("public_key")))) { L("The identity’s public and private keys do not match.") }
        val label = raw.getString("label"); check(label.isNotBlank() && label.length <= 80)
        val held = Credential(obj("transport" to "legacy", "endpoint" to "", "node_id" to node, "user_id" to uid,
            "device_id" to b64(public), "label" to label, "seed" to b64(seed), "signer_info" to raw.getString("signer_info"), "public_username" to raw.optString("public_username")))
        IdentityStore(context).save(held); secret.fill(0); seed.fill(0); return held
    }
    fun passport(credential: Credential): String {
        val format = DateTimeFormatter.ofPattern("yyyyMMddHHmmss'UTC'").withZone(ZoneOffset.UTC)
        val now = Instant.now(); val payload = "CertFor=Self;EndTime=${format.format(now.plusSeconds(900))};SignTime=${format.format(now)};"
        val bytes = payload.toByteArray()
        val signature = Ed25519Signer().run { init(true, Ed25519PrivateKeyParameters(credential.seed, 0)); update(bytes, 0, bytes.size); generateSignature() }
        return obj("Signature" to Base64.getEncoder().encodeToString(signature), "SignerID" to credential.user,
            "SignerInfo" to credential.json.optString("signer_info"), "KeyType" to "sodiumv2", "Version" to 1, "Data" to payload).toString()
    }
    private suspend fun sid(credential: Credential, resolver: NodeResolver): String = mutex.withLock {
        sessions[credential.scope]?.takeIf { System.currentTimeMillis() - it.at < 45 * 60_000 }?.let { return@withLock it.sid }
        val origin = resolver.current()
        val record = Http.rpc(origin, "LoginWithPPT", listOf(passport(credential))) as? JSONObject ?: error(L("Invalid login reply"))
        val id = record.optString("Sid", record.optString("sid")); val uid = record.optString("Uid", record.optString("uid"))
        check(id.isNotEmpty() && uid.isNotEmpty()) { L("The node did not accept this identity.") }
        if (uid != credential.user) { runCatching { Http.rpc(origin, "Logout", listOf(id, "LifeDrive rejected inconsistent key identity")) }; error(L("The node returned a different identity.")) }
        sessions[credential.scope] = Session(id, System.currentTimeMillis()); id
    }
    suspend fun call(credential: Credential, resolver: NodeResolver, op: String, values: Map<String, String>, chunk: ByteArray?): JSONObject {
        if (op == "ipfs_pin") {
            val cid = values.getValue("cid"); check(uk.inoku.lifedrive.platform.validCID(cid)) { L("Invalid IPFS CID") }
            val session = sid(credential, resolver); val origin = resolver.current()
            Http.rpc(origin, "IpfsPinAdd", listOf(session, true, "/ipfs/$cid"))
            Http.run(origin, "ipfs_import", values + ("sid" to session))
            return obj("pinned" to true)
        }
        try { return resolver.attempt { origin -> Http.run(origin, op, values.filterKeys { it != "storage_area" } + ("sid" to sid(credential, resolver)), chunk?.let { listOf(it) } ?: emptyList(), onResponse = { NodeConnection.responded(credential.scope) }) } }
        catch (e: Exception) { if (listOf("auth", "session", "invalid_sid", "expired").any { e.message?.contains(it) == true }) sessions.remove(credential.scope); throw e }
    }
    suspend fun close(credential: Credential, resolver: NodeResolver) {
        val session = sessions.remove(credential.scope) ?: return
        runCatching { Http.rpc(resolver.current(), "Logout", listOf(session.sid, "LifeDrive sign out")) }
    }
    fun qrEnvelope(text: String, credential: Credential): Pair<String, String> {
        val uri = android.net.Uri.parse(text)
        check(uri.scheme == "lifedrive" && uri.host == "qr-login" && uri.path == "/v1" && text.length < 4096) { L("That code is not a LifeDrive sign-in.") }
        check(uri.queryParameterNames.all { uri.getQueryParameters(it).size == 1 }) { L("Invalid browser code") }
        val token = uri.getQueryParameter("t").orEmpty(); val keyBytes = un64(uri.getQueryParameter("k").orEmpty())
        check(token.matches(Regex("[A-Za-z0-9_-]{22,64}")) && keyBytes.size == 32) { L("Invalid browser code") }
        val node = uri.getQueryParameter("n").orEmpty(); check(node.isEmpty() || node == credential.node) { L("That code is for a different LifeDrive.") }
        val sender = org.bouncycastle.crypto.params.X25519PrivateKeyParameters(java.security.SecureRandom())
        val public = sender.generatePublicKey().encoded; val shared = ByteArray(32)
        org.bouncycastle.crypto.agreement.X25519Agreement().apply { init(sender); calculateAgreement(org.bouncycastle.crypto.params.X25519PublicKeyParameters(keyBytes, 0), shared, 0) }
        val derived = ByteArray(32)
        org.bouncycastle.crypto.generators.HKDFBytesGenerator(org.bouncycastle.crypto.digests.SHA256Digest()).apply {
            init(org.bouncycastle.crypto.params.HKDFParameters(shared, keyBytes + public, "lifedrive.qr-login/v1".toByteArray())); generateBytes(derived, 0, 32)
        }
        val plain = obj("ppt" to passport(credential), "uid" to credential.user, "label" to credential.label,
            "public_username" to credential.json.optString("public_username"), "node_id" to credential.node).toString().toByteArray()
        val nonce = randomBytes(12)
        val cipher = org.bouncycastle.crypto.modes.ChaCha20Poly1305()
        cipher.init(true, org.bouncycastle.crypto.params.AEADParameters(org.bouncycastle.crypto.params.KeyParameter(derived), 128, nonce, token.toByteArray()))
        val encrypted = ByteArray(cipher.getOutputSize(plain.size))
        val written = cipher.processBytes(plain, 0, plain.size, encrypted, 0); cipher.doFinal(encrypted, written)
        return token to b64(public + nonce + encrypted)
    }
}
