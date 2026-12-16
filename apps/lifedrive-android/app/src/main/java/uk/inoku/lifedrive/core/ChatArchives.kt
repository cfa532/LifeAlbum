package uk.inoku.lifedrive.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.JsonReader
import android.util.JsonToken
import org.json.JSONObject
import org.json.JSONArray
import java.security.KeyStore
import java.io.ByteArrayInputStream
import java.io.InputStreamReader
import java.time.OffsetDateTime
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/** A chat app whose history is backed up from a computer. [folder] is the persisted folder name. */
enum class ChatApp(val folder: String) {
    WeChat("WeChat"), Line("LINE");

    val label get() = when (this) { WeChat -> L("WeChat"); Line -> L("LINE") }

    companion object {
        fun byFolder(name: String) = entries.firstOrNull { it.folder == name }

    }
}

/** `/<device>/<App>/<account>/` with its key.json and index.json.enc (docs/LIFEDRIVE_WECHAT_INGESTER.md §8a). */
data class ChatArchive(val path: String, val keyFile: DriveObject, val index: DriveObject) {
    val isWeChat get() = path.trimStart('/').split('/').getOrNull(1) == "WeChat"
}

data class ChatSummary(val id: String, val name: String, val isRoom: Boolean, val lastTime: OffsetDateTime?,
                       val lastPreview: String, val messages: Int, val months: List<String>, val archive: ChatArchive,
                       val avatar: ByteArray? = null, val ownerAvatar: ByteArray? = null,
                       val senderAvatars: Map<String, ByteArray> = emptyMap()) {
    fun avatarFor(message: ChatMessage): ByteArray? = if (message.fromMe) ownerAvatar
        else senderAvatars[message.senderId] ?: avatar.takeUnless { isRoom }
}

/** One block of a WeChat note: text, or a picture, video or file (iOS: ChatNoteItem).
 * The attachment is null when the computer never had the file. */
data class ChatNoteItem(val kind: String, val text: String = "", val name: String = "", val attachment: ChatAttachment? = null)

/** [items] are a WeChat note's blocks in order, null for every other message;
 * [text] still holds the note's whole text for search and the chat list. */
data class ChatMessage(val time: OffsetDateTime?, val fromMe: Boolean, val sender: String, val type: Int, val text: String,
                       val senderId: String = "", val attachment: ChatAttachment? = null, val id: String = "",
                       val items: List<ChatNoteItem>? = null) {
    fun bubbleText(inGroup:Boolean):String {
        if(!inGroup || type!=1 || !text.contains('\n'))return display
        val line=text.substringBefore('\n').trimEnd('\r')
        if(!line.endsWith(":") || line.length>256)return display
        val user=line.dropLast(1)
        return if(user.startsWith("wxid_") || user==sender || hex(sha(user.toByteArray()))==senderId)text.substringAfter('\n') else display
    }
    /** Message bodies the ingester keeps as raw XML (calls, locations, contact cards) are named rather than shown. */
    val display get() = when (type) {
        1 -> text
        3 -> L("[Photo]")
        34 -> L("[Voice message]")
        43 -> L("[Video]")
        47 -> L("[Sticker]")
        49 -> text.ifEmpty { L("[Shared item]") }
        50 -> L("[Call]")
        48 -> L("[Location]")
        42 -> L("[Contact card]")
        else -> text.ifEmpty { L("[Message]") }
    }
}

/** Explicit http(s) URLs in chat text (iOS: ChatLinks). ASCII URL characters only, so CJK text or punctuation written right after a link is not part of it. */
object ChatLinks {
    /** Links longer than this show their start and "…"; the tap opens the whole link. */
    const val SHOWN_LENGTH=40
    fun shortened(link:String)=if(link.length>SHOWN_LENGTH)link.take(SHOWN_LENGTH-1)+"…" else link
    private val pattern=Regex("https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]+",RegexOption.IGNORE_CASE)
    fun ranges(text:String):List<IntRange> = pattern.findAll(text).mapNotNull { match ->
        var end=match.range.last
        while(end>=match.range.first){
            val link=text.substring(match.range.first,end+1);val last=text[end]
            if(last in ".,;:!?'\"" || (last==')' && link.count{it=='('}<link.count{it==')'}))end-- else break
        }
        val link=text.substring(match.range.first,end+1)
        if(link.contains("://") && !link.endsWith("://"))match.range.first..end else null
    }.toList()
}

object ChatArchives {
    fun archives(app: ChatApp, objects: List<DriveObject>): List<ChatArchive> {
        val keys = mutableMapOf<String, DriveObject>(); val indexes = mutableMapOf<String, DriveObject>()
        for (item in objects) {
            // Runs on every recomposition over the whole backup listing; split
            // only the two names that can match (same as iOS).
            if (item.folder || !(item.path.endsWith("/key.json") || item.path.endsWith("/index.json.enc"))) continue
            val parts = item.path.split('/')
            if (parts.size != 5 || parts[0].isNotEmpty() || parts[2] != app.folder) continue
            when (parts[4]) { "key.json" -> keys[item.parent] = item; "index.json.enc" -> indexes[item.parent] = item }
        }
        return indexes.mapNotNull { (path, index) -> keys[path]?.let { ChatArchive(path, it, index) } }.sortedBy { it.path }
    }

    suspend fun read(client: DriveClient, item: DriveObject): ByteArray = client.readCachedContents(item)

    suspend fun open(client:DriveClient,item:DriveObject,name:String,key:ByteArray,version:String?=null):ByteArray {
        var current=item
        repeat(3){attempt->
            try{
                val bytes=client.readCachedContents(current,version)
                return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default){ChatCrypto.open(bytes,name,key)}
            }
            catch(e:kotlinx.coroutines.CancellationException){throw e}
            catch(e:Exception){
                client.discardCachedContents(current,version)
                if(attempt==2)throw e
                current=client.backupObject(item.path)?:throw e
            }
        }
        error(L("This file is not in the backup yet."))
    }

    /** The index's rows, with the avatars this phone already holds. The avatar
     * file is one object of about 12 MB, sent whole when any avatar changes;
     * waiting for it kept new chats off the screen on a slow link, so callers
     * show these rows first and read it with loadAvatars afterwards. */
    suspend fun loadSummaries(json:ByteArray,archive:ChatArchive,client:DriveClient,avatars:Map<String,ByteArray>):List<ChatSummary>{
        val cutoffs=ChatDeletions.read(client,client.context,archive.path)
        return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default){
            summaries(json,archive,avatars).filter{row->val cutoff=cutoffs[row.id]?:0;cutoff==0L||(row.lastTime?.toEpochSecond()?:0)>cutoff}
        }
    }

    /** The avatar file this index names; null for an index without one, whose
     * avatars, if any, are its own. */
    suspend fun loadAvatars(json:ByteArray,archive:ChatArchive,key:ByteArray,client:DriveClient):Map<String,ByteArray>?{
        val (file,tag)=kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default){
            // The index can contain thousands of conversations and embedded
            // avatars. Read only its reference fields here, without a full
            // JSONObject allocation on the caller's UI thread.
            JsonReader(InputStreamReader(ByteArrayInputStream(json),Charsets.UTF_8)).use{reader->
                var file="";var tag=""
                reader.beginObject()
                while(reader.hasNext()){
                    val name=reader.nextName()
                    if(reader.peek()==JsonToken.NULL){reader.skipValue();continue}
                    when(name){
                        "avatars_file"->file=reader.nextString()
                        "avatars_tag"->tag=reader.nextString()
                        else->reader.skipValue()
                    }
                }
                reader.endObject()
                file to tag
            }
        }
        if(file.isEmpty())return null
        check(file=="avatars.json"){L("Unsupported backup format")}
        val item=client.backupObject(archive.path+"/"+file+".enc")?:error(L("This file is not in the backup yet."))
        val bytes=open(client,item,file,key,tag.takeIf{it.isNotEmpty()})
        return kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Default){
            val images=JSONObject(bytes.toString(Charsets.UTF_8))
            check(images.optInt("version")==1){L("Unsupported backup format")}
            decodeAvatars(images)
        }
    }

    private fun decodeAvatars(source:JSONObject):Map<String,ByteArray> = buildMap {
        source.optJSONObject("avatars")?.let{images->
            for(id in images.keys())decodeAvatar(images.optString(id))?.let{put(id,it)}
        }
    }

    /**
     * One person can back up several WeChat accounts. Each unlocked archive's
     * encrypted index names its account; locked archives and archives written
     * before the index carried a name are left out. Same as iOS.
     */
    suspend fun accountLabels(context:Context,client:DriveClient):JSONArray {
        val store=ChatKeyStore(context);val labels=JSONArray()
        // Ask the node, as the chat list does: the cached backup listing does
        // not include the chat archives.
        for(archive in client.chatArchives(ChatApp.WeChat)){
            val file=ChatCrypto.keyFile(read(client,archive.keyFile))
            val key=store.load(file.salt)?:continue
            val index=JSONObject(open(client,archive.index,"index.json",key).toString(Charsets.UTF_8))
            val id=index.optString("owner_wechat_id")
            if(id.isEmpty())continue
            labels.put(JSONObject().put("path",archive.path).put("name",index.optString("owner_name")).put("wechat_id",id)
                .put("avatar",index.optString("owner_avatar")))
        }
        return labels
    }

    fun summaries(json: ByteArray, archive: ChatArchive,held:Map<String,ByteArray> = emptyMap()): List<ChatSummary> {
        val index = JSONObject(json.toString(Charsets.UTF_8))
        val list = index.getJSONArray("conversations")
        val avatars = if (index.has("avatars")) decodeAvatars(index) else held
        return (0 until list.length()).map { i ->
            val c = list.getJSONObject(i)
            val months = c.optJSONArray("months")?.let { m -> (0 until m.length()).map { m.getString(it) } }.orEmpty().sortedDescending()
            val avatar = avatars[c.getString("id")]?:decodeAvatar(c.optString("avatar"))
            ChatSummary(c.getString("id"), c.getString("name"), c.optBoolean("is_room"), date(c.optString("last_time")),
                c.optString("last_preview"), c.optInt("messages"), months, archive, avatar,
                avatars[index.optString("owner_id")], avatars)
        }
    }

    /** The month file's path relative to its archive, which is also its associated data. */
    fun monthName(chat: ChatSummary, month: String) = "chats/${chat.id}/$month.json"

    fun messages(json: ByteArray, source: String = "cached"): List<ChatMessage> = messagePage(json, source, 0).first

    /** Count with skipValue, then decode only the screenful at the end. Earlier
     * rows allocate no message, attachment, date, or intermediate JSON objects. */
    fun latestMessages(json: ByteArray, source: String, limit: Int): List<ChatMessage> {
        require(limit > 0)
        val count = messagePage(json, source, Int.MAX_VALUE).second
        return messagePage(json, source, (count - limit).coerceAtLeast(0)).first
    }

    private fun messagePage(json: ByteArray, source: String, start: Int): Pair<List<ChatMessage>, Int> =
        JsonReader(InputStreamReader(ByteArrayInputStream(json), Charsets.UTF_8)).use { reader ->
            val result = mutableListOf<ChatMessage>()
            var count = 0
            var found = false
            reader.beginObject()
            while (reader.hasNext()) {
                if (reader.nextName() != "messages") { reader.skipValue(); continue }
                check(!found) { L("Unsupported backup format") }
                found = true
                reader.beginArray()
                while (reader.hasNext()) {
                    if (count < start) reader.skipValue() else result += message(reader, "$source:$count")
                    count++
                }
                reader.endArray()
            }
            reader.endObject()
            check(found && reader.peek() == JsonToken.END_DOCUMENT) { L("Unsupported backup format") }
            result to count
        }

    private fun message(reader: JsonReader, fallbackID: String): ChatMessage {
        var time = ""; var fromMe = false; var sender = ""; var type = 1
        var text = ""; var senderID = ""; var id = fallbackID; var attachment: ChatAttachment? = null
        var items: List<ChatNoteItem>? = null
        reader.beginObject()
        while (reader.hasNext()) {
            val name = reader.nextName()
            if (reader.peek() == JsonToken.NULL) { reader.skipValue(); continue }
            when (name) {
                "time" -> time = reader.nextString()
                "from_me" -> fromMe = reader.nextBoolean()
                "sender" -> sender = reader.nextString()
                "type" -> type = reader.nextInt()
                "text" -> text = reader.nextString()
                "sender_id" -> senderID = reader.nextString()
                "cache_id" -> id = reader.nextString().ifEmpty { fallbackID }
                "attachment" -> attachment = ChatAttachment.from(jsonValue(reader) as JSONObject)
                "items" -> items = (jsonValue(reader) as JSONArray).let { array ->
                    (0 until array.length()).map { index ->
                        val item = array.getJSONObject(index)
                        ChatNoteItem(item.optString("kind"), item.optString("text"), item.optString("name"),
                            item.optJSONObject("attachment")?.let(ChatAttachment::from))
                    }
                }.takeIf { it.isNotEmpty() }
                else -> reader.skipValue()
            }
        }
        reader.endObject()
        val title = text.replace('\\', '/').substringAfterLast('/')
        val file = attachment?.let { a ->
            if (type == 49 && a.kind == "file" && title.substringAfterLast('.', "").isNotEmpty() && a.originalName.isEmpty())
                a.copy(name = title, originalName = title, originalExtension = title.substringAfterLast('.').lowercase()) else a
        }
        return ChatMessage(date(time), fromMe, sender, type, text, senderID, file, id, items)
    }

    private fun jsonValue(reader: JsonReader): Any = when (reader.peek()) {
        JsonToken.BEGIN_OBJECT -> JSONObject().also { objectValue ->
            reader.beginObject()
            while (reader.hasNext()) objectValue.put(reader.nextName(), jsonValue(reader))
            reader.endObject()
        }
        JsonToken.BEGIN_ARRAY -> JSONArray().also { array ->
            reader.beginArray()
            while (reader.hasNext()) array.put(jsonValue(reader))
            reader.endArray()
        }
        JsonToken.BOOLEAN -> reader.nextBoolean()
        JsonToken.NUMBER -> reader.nextString().let { it.toLongOrNull() ?: it.toDouble() }
        JsonToken.STRING -> reader.nextString()
        JsonToken.NULL -> { reader.nextNull(); JSONObject.NULL }
        else -> error(L("Unsupported backup format"))
    }

    private fun date(text: String) = runCatching { OffsetDateTime.parse(text) }.getOrNull()
    fun decodeAvatar(encoded: String): ByteArray? = if (encoded.isNotEmpty())
        runCatching { Base64.decode(encoded, Base64.NO_WRAP) }.getOrNull() else null
}

data class ChatAttachmentPart(val file:String,val offset:Long,val size:Int)
data class ChatAttachment(val id:String,val name:String,val kind:String,val format:String,val size:Long,val sha256:String,
                          val parts:List<ChatAttachmentPart>,val conversationId:String,val conversations:List<String>,val time:String,
                          val preview:ChatAttachment?=null,val originalName:String="",val originalExtension:String="",val mimeType:String="",val conversationTimes:Map<String,Long> = emptyMap(),
                          val thumbnail: ChatAttachment? = null, val relativePath: String = "") {
    val weChatThumbnail get() = thumbnail ?: preview.takeIf {
        format == "wechat-dat" && relativePath.ifEmpty { name }.endsWith("_t.dat")
    }
    val userFile get()=if(format=="wechat-dat")preview else this
    val userName get()=userFile?.displayName?:L("[Photo]")
    val isImage get()=format.lowercase() in listOf("jpg","jpeg","png","gif","webp","heic")
    val displayName get()=originalName.ifEmpty{name}
    val fileExtension get()=originalExtension.ifEmpty{if(format=="wechat-dat")"dat" else displayName.substringAfterLast('.',"").ifEmpty{format}}.lowercase().filter{it in 'a'..'z'||it in '0'..'9'}
    val fileName get()=displayName.replace('\\','/').substringAfterLast('/').let{base->if(fileExtension.isEmpty())base else base.substringBeforeLast('.',base)+"."+fileExtension}
    val contentMime get()=mimeType.takeUnless{it.isEmpty()||it=="application/octet-stream"}?:when(fileExtension){
        "ppt"->"application/vnd.ms-powerpoint"
        "pptx"->"application/vnd.openxmlformats-officedocument.presentationml.presentation"
        "doc"->"application/msword"
        "docx"->"application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        "xls"->"application/vnd.ms-excel"
        "xlsx"->"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        else->mime(fileName)
    }
    companion object {
        fun from(json:JSONObject):ChatAttachment = ChatAttachment(json.getString("id"),json.getString("name"),json.getString("kind"),
            json.getString("format"),json.getLong("size"),json.getString("sha256"),json.rows("parts").map {
                ChatAttachmentPart(it.getString("file"),it.getLong("offset"),it.getInt("size"))
            },json.optString("conversation_id"),json.optJSONArray("conversation_ids")?.let { a->(0 until a.length()).map{a.getString(it)} }.orEmpty(),
            json.optString("time"),json.optJSONObject("preview")?.let(::from),json.optString("original_name"),json.optString("original_extension"),json.optString("mime_type"),json.optJSONObject("conversation_times")?.let{times->times.keys().asSequence().associateWith{times.optLong(it)}}.orEmpty(),
            json.optJSONObject("thumbnail")?.let(::from), json.optString("relative_path"))
    }
}

/** Plaintext control and status are readable before unlocking chat archives. */
object ChatBackup {
    private fun preferences(context: Context, identity: Credential) = context.getSharedPreferences(
        "chat-control-${identity.scope}-g${ContentReset.generation(context, identity)}", Context.MODE_PRIVATE)
    // app is the backup folder name ("WeChat" or "LINE"); each keeps its own
    // cached switch and status so one app's state never masks the other's.
    fun cachedEnabled(context: Context, identity: Credential, app: String = "WeChat"): Boolean? = preferences(context, identity).let {
        if (it.contains(app)) it.getBoolean(app, false) else null
    }
    fun rememberEnabled(context: Context, identity: Credential, enabled: Boolean, app: String = "WeChat") {
        preferences(context, identity).edit().putBoolean(app, enabled).apply()
    }
    fun cachedSummary(context:Context,identity:Credential,app: String = "WeChat"):JSONObject? = runCatching {
        preferences(context,identity).getString("$app-status",null)?.let(::JSONObject)
    }.getOrNull()
    fun rememberSummary(context:Context,identity:Credential,status:JSONObject,app: String = "WeChat") {
        preferences(context,identity).edit().putString("$app-status",status.toString()).apply()
    }
    suspend fun json(client: DriveClient, name: String, app: String = "WeChat"): JSONObject? {
        val item = client.backupObject("/$app/$name.json") ?: return null
        return JSONObject(ChatArchives.read(client, item).toString(Charsets.UTF_8)).also {
            check(it.getInt("version") == 1) { L("This chat backup uses a format this app does not support. Update LePan.") }
        }
    }

    suspend fun set(client: DriveClient, enabled: Boolean, cache: java.io.File, app: String = "WeChat") {
        client.prepareBackupUploads()
        val existing = client.backupObject("/$app/control.json")
        val file = java.io.File.createTempFile("chat-control-", ".json", cache)
        try {
            file.writeText(JSONObject().put("version", 1).put("backup", enabled)
                .put("updated_at", OffsetDateTime.now().toString()).toString())
            client.upload(file, "/$app", name = "control.json", replacing = existing?.cid.orEmpty())
            // Account-level queue metadata has no storage_area echo.
            client.household.call("backups.commit", mapOf("storage_area" to "backups"))
        } finally { file.delete() }
    }
}

/** Chats are encrypted on the computer with a key derived from the chat-backup password (§8a). */
object ChatCrypto {
    private val magic = "LPC1".toByteArray()
    private val checkText = "lepan chat archive".toByteArray()

    class KeyFile(val iterations: Int, val salt: String, val check: String)

    fun keyFile(json: ByteArray): KeyFile {
        val o = JSONObject(json.toString(Charsets.UTF_8))
        val salt = o.optString("salt")
        check(o.optInt("version") == 1 && o.optString("kdf") == "pbkdf2-sha256" && o.optInt("iterations") >= 100_000 &&
            runCatching { Base64.decode(salt, Base64.DEFAULT).size >= 16 }.getOrDefault(false)) {
            L("This chat backup uses a format this app does not support. Update LePan.")
        }
        return KeyFile(o.getInt("iterations"), salt, o.getString("check"))
    }

    /** Derives and checks the key; null means the password is wrong. Slow: call off the main thread. */
    fun key(password: String, file: KeyFile): ByteArray? {
        val spec = PBEKeySpec(password.toCharArray(), Base64.decode(file.salt, Base64.DEFAULT), file.iterations, 256)
        val key = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        spec.clearPassword()
        val check = runCatching { open(Base64.decode(file.check, Base64.DEFAULT), "key-check", key) }.getOrNull()
        return if (check != null && check.contentEquals(checkText)) key else null
    }

    /** `"LPC1" ‖ nonce ‖ ciphertext ‖ tag`, bound to the file's relative name. */
    fun open(data: ByteArray, name: String, key: ByteArray): ByteArray {
        check(data.size > magic.size + 28 && data.copyOfRange(0, magic.size).contentEquals(magic)) { L("This chat backup file is damaged.") }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, data, magic.size, 12))
        cipher.updateAAD(name.toByteArray())
        return try { cipher.doFinal(data, magic.size + 12, data.size - magic.size - 12) }
        catch (e: Exception) { throw IllegalStateException(L("This chat backup file is damaged.")) }
    }
}

/** Derived chat keys, one per archive salt; only Keystore ciphertext enters preferences. */
class ChatKeyStore(context: Context) {
    private val prefs = context.getSharedPreferences("chat-keys", Context.MODE_PRIVATE)
    private fun wrapping(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey("lifedrive.chat-keys.v1", null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder("lifedrive.chat-keys.v1", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    @Synchronized fun load(salt: String): ByteArray? {
        val bytes = prefs.getString(salt, null)?.let { Base64.decode(it, Base64.NO_WRAP) } ?: return null
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, wrapping(), GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
            cipher.updateAAD(salt.toByteArray())
            cipher.doFinal(bytes.copyOfRange(12, bytes.size))
        }.getOrNull()
    }
    @Synchronized fun save(salt: String, key: ByteArray) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding"); cipher.init(Cipher.ENCRYPT_MODE, wrapping()); cipher.updateAAD(salt.toByteArray())
        prefs.edit().putString(salt, Base64.encodeToString(cipher.iv + cipher.doFinal(key), Base64.NO_WRAP)).apply()
    }
    @Synchronized fun forget() { prefs.edit().clear().commit() }
    fun sealPage(bytes:ByteArray,aad:ByteArray):ByteArray {
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,wrapping());cipher.updateAAD(aad)
        return cipher.iv+cipher.doFinal(bytes)
    }
    fun openPage(bytes:ByteArray,aad:ByteArray):ByteArray {
        check(bytes.size>=28)
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,wrapping(),GCMParameterSpec(128,bytes.copyOfRange(0,12)));cipher.updateAAD(aad)
        return cipher.doFinal(bytes.copyOfRange(12,bytes.size))
    }
}

/** Deletion times belong to the LePan user/archive, not to the viewing phone. */
object ChatDeletions {
    private val memory=java.util.concurrent.ConcurrentHashMap<String,Map<String,Long>>()
    private fun scope(identity:Credential,context:Context)="chat-deletions-${identity.scope}-g${ContentReset.generation(context,identity)}"
    private fun cacheKey(identity:Credential,context:Context,archive:String)=scope(identity,context)+":"+archive
    fun cached(identity:Credential,context:Context,archive:String):Map<String,Long> = memory.getOrPut(cacheKey(identity,context,archive)) {
        val value=JSONObject(context.getSharedPreferences(scope(identity,context),Context.MODE_PRIVATE).getString(archive,"{}")?:"{}")
        value.keys().asSequence().associateWith{value.optLong(it)}
    }
    private suspend fun save(client:DriveClient,context:Context,archive:String,values:Map<String,Long>)=kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO){
        if(client.household.contentGeneration!=ContentReset.generation(context,client.identity))throw ContentResetException()
        val name=scope(client.identity,context)
        check(context.getSharedPreferences(name,Context.MODE_PRIVATE).edit().putString(archive,JSONObject(values).toString()).commit())
        memory["$name:$archive"]=values
    }
    // Account-level calls, as on iOS: the reply names no storage area, so the
    // backup client's storage-area check would reject it.
    suspend fun read(client:DriveClient,context:Context,archive:String):Map<String,Long>{
        if(archive.split('/').getOrNull(2)!="WeChat")return emptyMap()
        val result=try{client.household.call("chat.deletions",mapOf("archive" to archive,"storage_area" to "backups"))}
        catch(e:kotlinx.coroutines.CancellationException){throw e}
        catch(e:Exception){if(e.message.orEmpty().contains("not available in household mode"))return emptyMap();throw e}
        val rows=result.optJSONObject("cutoffs")?:JSONObject()
        val values=rows.keys().asSequence().associateWith{rows.optLong(it)};save(client,context,archive,values);return values
    }
    suspend fun delete(client:DriveClient,context:Context,chat:ChatSummary){
        val result=client.household.call("chat.delete",mapOf("archive" to chat.archive.path,"chat_id" to chat.id,"storage_area" to "backups","operation_id" to java.util.UUID.randomUUID().toString()))
        val cutoff=result.getLong("cutoff");val values=cached(client.identity,context,chat.archive.path).toMutableMap()
        values[chat.id]=maxOf(values[chat.id]?:0,cutoff);save(client,context,chat.archive.path,values)
    }
    fun allows(identity:Credential,context:Context,archive:String,id:String,time:OffsetDateTime?):Boolean{
        val cutoff=cached(identity,context,archive)[id]?:0;return cutoff==0L||(time?.toEpochSecond()?:0)>cutoff
    }
    fun allows(identity:Credential,context:Context,archive:String,item:ChatAttachment,conversation:String?=null):Boolean{
        val cutoffs=cached(identity,context,archive);val ids=conversation?.let{listOf(it)}?:((listOf(item.conversationId)+item.conversations).filter{it.isNotEmpty()})
        return ids.isEmpty()||ids.any{id->val cutoff=cutoffs[id]?:0;cutoff==0L||(item.conversationTimes[id]?:0)>cutoff}
    }
}
