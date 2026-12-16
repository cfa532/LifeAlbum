package uk.inoku.lifedrive.core

import android.content.Context
import android.net.Uri
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import kotlinx.coroutines.*
import org.bouncycastle.crypto.agreement.X25519Agreement
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.params.*
import org.bouncycastle.crypto.signers.Ed25519Signer
import org.json.JSONObject
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** The setup screen cannot know what an invitation is for until it is read, so it prefills the name
 *  last typed there, else [DEFAULT_PAIRING_USER_NAME]. An invitation that creates another user on a node that already has an Owner
 *  must not leave that user named Owner too, so [HouseholdClient.pair] swaps in [generatedInvitedUserName]
 *  (user plus three random digits) when the prefilled name was not changed. */
const val DEFAULT_PAIRING_USER_NAME = "Owner"
fun generatedInvitedUserName(): String = "user${(100..999).random()}"

/** Model only: no personal device name, serial number, or extra permission. */
fun defaultPairingDeviceName(): String = Build.MODEL.orEmpty()
    .filterNot { it.isISOControl() }.trim().take(60)
    .takeUnless { it.isBlank() || it.equals("unknown", ignoreCase = true) }
    ?: L("Android phone")

data class Credential(val json: JSONObject) {
    @Volatile private var cachedScope: Pair<String, String>? = null
    val node get() = json.getString("node_id")
    val endpoint get() = json.getString("endpoint").trimEnd('/')
    val transport get() = json.optString("transport")
    val transportKey get() = json.optString("transport_key")
    val fingerprint get() = json.optString("certificate_sha256").lowercase()
    val seed get() = un64(json.getString("seed"))
    val user get() = json.optString("user_id")
    val device get() = json.optString("device_id")
    val label get() = json.optString("label", L("My Android"))
    val admin get() = json.optBoolean("administrator")
    val manager get() = admin || json.optBoolean("manage_devices")
    val scope: String get() {
        // Pairing fills in user/device/drive IDs after constructing Credential.
        // Cache by those inputs, so a completed identity never reuses its
        // provisional scope and normal UI reads do not hash it repeatedly.
        val input = "$APP_ID:$node:$user:${json.optString("drive_mid")}:$device"
        cachedScope?.let { if (it.first == input) return it.second }
        val value = hex(sha(input.toByteArray()))
        cachedScope = input to value
        return value
    }
}

/** Only ciphertext enters preferences. Android Keystore's AES key cannot be exported. */
class IdentityStore(context: Context) {
    private val prefs = context.getSharedPreferences("identities", Context.MODE_PRIVATE)
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("lifedrive.identity.v1", null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder("lifedrive.identity.v1", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    @Synchronized fun load(account: String = "active"): Credential? {
        val encoded = prefs.getString(account, null) ?: return null
        val bytes = un64(encoded)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        cipher.updateAAD(account.toByteArray())
        return Credential(JSONObject(cipher.doFinal(bytes.copyOfRange(12, bytes.size)).toString(Charsets.UTF_8)))
    }
    @Synchronized fun save(credential: Credential, account: String = "active") {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.ENCRYPT_MODE, key()); cipher.updateAAD(account.toByteArray())
        check(prefs.edit().putString(account, b64(cipher.iv + cipher.doFinal(credential.json.toString().toByteArray()))).commit()) { L("Could not save device identity") }
    }
    @Synchronized fun forget() { check(prefs.edit().clear().commit()) }
    @Synchronized fun remove(account: String) { prefs.edit().remove(account).commit() }
}

/** The address a call was queued for failed before the call was sent. */
private class AddressRetired : Exception()

class HouseholdClient(val credential: Credential, private val context: Context) {
    val contentGeneration = ContentReset.generation(context, credential)
    val resolver = NodeResolver(context, credential.node, credential.endpoint)
    suspend fun probeNode() {
        if (credential.transport in listOf("leither", "legacy")) {
            val origin = resolver.current()
            try {
                check(Http.rpc(origin, "GetVar", listOf("", "hostid"), 8000)?.toString() == credential.node) { L("Your node could not be reached.") }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { resolver.retire(origin); throw e }
        } else {
            try { Http.request(credential.endpoint + "/v1/request", fingerprint = credential.fingerprint, timeout = 8000) }
            catch (_: HttpStatusException) { /* An HTTP refusal still proves node access. */ }
        }
    }
    /** Only a Leither transport can be asked; a household reached directly over HTTPS has no GetVar, so its node is shown by ID. */
    suspend fun nodeName(): String {
        if (credential.transport !in listOf("leither", "legacy")) return ""
        val info = Http.rpc(resolver.current(), "GetVar", listOf("", "nodeinfo"), 8000) as? JSONObject ?: error(L("Invalid node response"))
        return info.optString("nodeName")
    }
    suspend fun call(op: String, values: Map<String, String> = emptyMap(), chunk: ByteArray? = null, binaryChunk: Boolean = false): JSONObject {
        // The legacy transport goes to the MApp's own entries, which keep no receipts.
        val replayable = NodeConnection.readOnly(op) || (credential.transport != "legacy" && NodeConnection.repeatableChange(op, values))
        return NodeConnection.request(credential.scope, replayable) { callOnce(op, values, chunk, binaryChunk) }
    }
    private suspend fun callOnce(op: String, values: Map<String, String>, chunk: ByteArray?, binaryChunk: Boolean, refreshEndpoint: Boolean = true): JSONObject {
        currentCoroutineContext().ensureActive()
        // Yield before timestamping/signing: waiting afterward can expire the request.
        MediaReadPriority.awaitBackgroundTurn()
        if (credential.transport == "legacy") return LegacySession.call(credential, resolver, op, values, chunk)
        if (contentGeneration != ContentReset.generation(context, credential)) throw ContentResetException()
        // A binary chunk leaves the signed body and travels as a binary argument beside the packet;
        // the body names its SHA-256 so the device signature still covers it.
        val binary = chunk != null && binaryChunk && credential.transport == "leither"
        val chunkDigest = if (binary) b64(java.security.MessageDigest.getInstance("SHA-256").digest(chunk)) else null
        val key = Ed25519PrivateKeyParameters(credential.seed, 0)
        val publicKey = b64(key.generatePublicKey().encoded)
        // The node accepts a request for 90 s from the time in it, so it is
        // signed when it is sent, after any wait for this app's turn.
        fun signedRequest(): Pair<ByteArray, ByteArray> {
            val body = obj("op" to op, "node_id" to credential.node, "time" to System.currentTimeMillis() / 1000,
                "nonce" to b64(randomBytes(24)), "values" to JSONObject(values + ("content_generation" to contentGeneration.toString())))
            if (chunkDigest != null) body.put("chunk_sha256", chunkDigest)
            else chunk?.let { body.put("chunk", Base64.getEncoder().encodeToString(it)) }
            val bytes = body.toString().toByteArray()
            val signed = "lifedrive-request/v1\n".toByteArray() + bytes
            return bytes to Ed25519Signer().run { init(true, key); update(signed, 0, signed.size); generateSignature() }
        }
        val reply = if (credential.transport == "leither") {
            val origin = resolver.current()
            try {
                var envelope: Envelope? = null
                val sealed = Http.run(origin, "household_request", listOfNotNull(if (binary) chunk else null),
                    onResponse = { NodeConnection.responded(credential.scope) }, priority = coverPriority(op, values)) {
                    // Another call may have found this address dead while this one waited its turn.
                    if (!resolver.holds(origin)) throw AddressRetired()
                    val (bytes, signature) = signedRequest()
                    Envelope(credential.node, credential.transportKey, obj("body" to String(bytes), "device_key" to publicKey, "signature" to b64(signature)))
                        .also { envelope = it }.let { mapOf("packet" to it.packet) }
                }
                (envelope ?: error(L("Invalid node response"))).open(sealed)
            } catch (e: CancellationException) { throw e }
            // Nothing was sent, so any request may go to the new address.
            catch (_: AddressRetired) { return callOnce(op, values, chunk, binaryChunk, refreshEndpoint) }
            catch (e: Exception) {
                // A read-only retry must rediscover the node after leaving its LAN, not repeat the saved LAN address.
                if (NodeConnection.connectionFailure(e)) { resolver.retire(origin); throw e }
                // The node's IP changes over time, and this session keeps the address
                // it resolved. Once the node has moved, something else can answer at
                // the old address. Retire it and send the request once more, newly
                // signed, to the node's rediscovered address: it never reached the
                // node. Any other failure is reported as-is.
                if (refreshEndpoint && answersAsAnotherNode(origin)) {
                    resolver.retire(origin)
                    return callOnce(op, values, chunk, binaryChunk, refreshEndpoint = false)
                }
                throw e
            }
        } else {
            val (bytes, signature) = signedRequest()
            JSONObject(Http.request(credential.endpoint + "/v1/request", bytes,
                mapOf("Content-Type" to "application/json", "X-LifeDrive-Key" to publicKey, "X-LifeDrive-Signature" to b64(signature)),
                fingerprint = credential.fingerprint, onResponse = { NodeConnection.responded(credential.scope) }).toString(Charsets.UTF_8))
        }
        currentCoroutineContext().ensureActive()
        ContentReset.accept(context, credential, contentGeneration, reply)
        return checked(reply)
    }
    /** Whether the address a request failed at now answers as some other machine: the
     * node's IP has changed and something else has the old one. Asked of Leither itself
     * (`hostid`), not judged from the failure: the node's own LifeDrive can fail after
     * carrying a request out (a timeout between Leither and the identity service, a
     * restart), and resending that would repeat it. Only a different answer proves the
     * request never reached this node; no answer at all proves nothing. */
    private suspend fun answersAsAnotherNode(origin: String): Boolean = try {
        Http.rpc(origin, "GetVar", listOf("", "hostid"), 6000)?.toString() != credential.node
    } catch (e: CancellationException) { throw e }
    // An HTTP status or an RPC error is an answer; an I/O failure is not.
    catch (e: Exception) { e !is java.io.IOException && !NodeConnection.connectionFailure(e) }
    companion object {
        suspend fun pair(context: Context, text: String, displayName: String, label: String, waiting: suspend (String) -> Unit): Credential {
            val ownerName = displayName.trim()
            check(ownerName.isNotBlank()) { L("Enter your name before pairing.") }
            check(text.toByteArray().size < 65536) { L("Invitation is too large") }
            val invite = CompactIdentity.expand(JSONObject(text))
            val kind = invite.optString("type")
            val userName = if (kind == "lifedrive-household-invite" && ownerName == DEFAULT_PAIRING_USER_NAME) generatedInvitedUserName() else ownerName
            // A key-auth identity file names the device it was made for ("Primary browser"). On this phone,
            // Settings should show the name typed while pairing, as it does for a household device.
            if (kind == "lifedrive-device-identity") return LegacySession.install(context, invite.put("label", label.trim().ifBlank { defaultPairingDeviceName() }.take(80)))
            check(kind in listOf("lifedrive-node-setup", "lifedrive-household-invite", "lifedrive-user-identity") && invite.optInt("version") == 1 && invite.optString("app_id") == APP_ID) { L("This is not a valid node or user invitation.") }
            val uri = Uri.parse(invite.getString("endpoint"))
            check(uri.host != null && uri.userInfo == null && uri.query == null && uri.fragment == null && uri.path.orEmpty() in listOf("", "/")) { L("Invalid node address") }
            check(invite.getString("node_id").matches(Regex("[A-Za-z0-9_-]{27}"))) { L("Invalid node ID") }
            if (invite.optString("transport") == "leither") {
                check(uri.scheme in listOf("http", "https") && un64(invite.getString("transport_key")).size == 32) { L("Invalid node transport") }
            } else check(uri.scheme == "https" && invite.getString("certificate_sha256").matches(Regex("[A-Fa-f0-9]{64}"))) { L("A pinned secure node address is required") }
            val deviceLabel = label.trim().ifBlank { defaultPairingDeviceName() }
            check(deviceLabel.toByteArray().size <= 240 && deviceLabel.none { it == '\n' || it == '\r' || it == '\u0000' }) { L("Enter a shorter device name on one line.") }
            val id = invite.getString("request_id"); val secret = invite.getString("secret")
            check(id.isNotBlank() && secret.isNotBlank()) { L("Incomplete invitation") }
            val store = IdentityStore(context); val account = "pending-${hex(sha(id.toByteArray()))}"
            val pending = store.load(account) ?: Credential(obj("node_id" to invite.getString("node_id"), "endpoint" to invite.getString("endpoint"),
                "transport" to invite.optString("transport"), "transport_key" to invite.optString("transport_key"), "certificate_sha256" to invite.optString("certificate_sha256").lowercase(),
                "seed" to b64(randomBytes(32)), "label" to deviceLabel))
            check(pending.node == invite.getString("node_id") && pending.transportKey == invite.optString("transport_key") && pending.fingerprint == invite.optString("certificate_sha256").lowercase() && pending.endpoint == invite.getString("endpoint").trimEnd('/')) { L("Invitation identity changed") }
            pending.json.put("label", deviceLabel)
            store.save(pending, account)
            val client = HouseholdClient(pending, context)
            val op = when (kind) { "lifedrive-node-setup" -> "setup.claim"; "lifedrive-household-invite" -> "member.accept"; else -> "devices.request_binding" }
            var result = client.call(op, mapOf("request_id" to id, "secret" to secret, "display_name" to userName, "label" to deviceLabel, "platform" to "android"))
            withTimeout(600_000) {
                while (kind == "lifedrive-user-identity" && !result.has("user_id")) {
                    waiting(result.optString("verification_code")); delay(3000)
                    result = client.call("devices.binding_status", mapOf("request_id" to id))
                }
            }
            listOf("user_id", "device_id", "drive_mid", "identity_mid").forEach { check(result.optString(it).isNotBlank()) { L("The node has not completed setup") }; pending.json.put(it, result.getString(it)) }
            listOf("display_name", "administrator", "manage_devices").forEach { if (result.has(it)) pending.json.put(it, result.get(it)) }
            currentCoroutineContext().ensureActive()
            store.save(pending); store.remove(account)
            return pending
        }
    }
}

private class Envelope(node: String, serverKey: String, proof: JSONObject) {
    private val aad = node.toByteArray()
    private val responseKey: ByteArray
    val packet: String
    init {
        val server = X25519PublicKeyParameters(un64(serverKey), 0)
        val ephemeral = X25519PrivateKeyParameters(SecureRandom())
        val publicBytes = ephemeral.generatePublicKey().encoded
        val shared = ByteArray(32); X25519Agreement().apply { init(ephemeral); calculateAgreement(server, shared, 0) }
        val salt = publicBytes + server.encoded
        fun derive(direction: String) = ByteArray(32).also { HKDFBytesGenerator(SHA256Digest()).apply { init(HKDFParameters(shared, salt, "lifedrive-transport/v1:$node:$direction".toByteArray())); generateBytes(it, 0, 32) } }
        responseKey = derive("response")
        val nonce = randomBytes(12)
        packet = obj("key" to b64(publicBytes), "nonce" to b64(nonce), "data" to b64(crypt(Cipher.ENCRYPT_MODE, derive("request"), nonce, proof.toString().toByteArray()))).toString()
    }
    private fun crypt(mode: Int, key: ByteArray, nonce: ByteArray, bytes: ByteArray): ByteArray {
        check(nonce.size == 12)
        return Cipher.getInstance("AES/GCM/NoPadding").run { init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce)); updateAAD(aad); doFinal(bytes) }
    }
    fun open(reply: JSONObject) = JSONObject(crypt(Cipher.DECRYPT_MODE, responseKey, un64(reply.getString("nonce")), un64(reply.getString("data"))).toString(Charsets.UTF_8))
}

fun browserCode(text: String, credential: Credential): Map<String, String> {
    check(text.toByteArray().size < 4096)
    val uri = Uri.parse(text)
    check(uri.scheme == "lifedrive" && uri.host == "browser-pair" && uri.path == "/v1" && uri.userInfo == null) { L("Scan the code shown by LifeDrive in your browser.") }
    val fields = uri.queryParameterNames.associateWith { check(uri.getQueryParameters(it).size == 1); uri.getQueryParameter(it).orEmpty() }
    check(fields["n"] == credential.node && fields["a"] == APP_ID && fields["t"] == credential.transportKey) { L("This code belongs to a different LifeDrive node.") }
    val id = fields.getValue("r"); val key = fields.getValue("k"); val expiry = fields.getValue("x"); val label = fields.getValue("l"); val signature = fields.getValue("s")
    check(id.matches(Regex("[A-Za-z0-9_-]{43}")) && un64(key).size == 32 && un64(signature).size == 64 && label.isNotBlank() && label.toByteArray().size <= 240 && label.none { it == '\n' || it == '\r' || it == '\u0000' }) { L("Invalid browser code") }
    val now = System.currentTimeMillis() / 1000
    check(expiry.toLong() in (now + 1)..(now + 600)) { L("This code expired. Show a new code in the browser.") }
    val proof = listOf("lifedrive-browser-pair/v1", id, credential.node, APP_ID, key, expiry, label).joinToString("\n").toByteArray()
    check(Ed25519Signer().run { init(false, Ed25519PublicKeyParameters(un64(key), 0)); update(proof, 0, proof.size); verifySignature(un64(signature)) }) { L("Invalid browser signature") }
    return mapOf("request_id" to id, "public_key" to key, "signature" to signature, "expires" to expiry, "label" to label)
}
