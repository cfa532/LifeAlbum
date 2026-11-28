package uk.inoku.lifedrive.core

import android.content.Context
import android.graphics.Bitmap
import android.util.Base64
import android.util.LruCache
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

data class CachedChatAccount(val archive:ChatArchive,val keyFile:ChatCrypto.KeyFile,val keyTag:String,val chats:List<ChatSummary>) {
    fun key(store:ChatKeyStore)=store.load(keyFile.salt)?.takeIf{hex(sha(it))==keyTag}
}
data class CachedLockedChat(val archive:ChatArchive,val keyFile:ChatCrypto.KeyFile)
data class CachedChatList(val archives:List<ChatArchive>,val accounts:List<CachedChatAccount>,val locked:List<CachedLockedChat>,val rowAvatars:Map<String,Bitmap> = emptyMap()) {
    fun preparedAvatars():CachedChatList {
        val images=accounts.flatMap{it.chats}.sortedByDescending{it.lastTime}.take(40).mapNotNull{chat->
            chat.avatar?.let(ChatAvatarImages::image)?.let{chat.archive.path+"/"+chat.id to it}
        }.toMap()
        return copy(rowAvatars=images)
    }
    fun unlocked(store:ChatKeyStore)=accounts.filter{it.key(store)!=null}
    fun lockedAccounts(store:ChatKeyStore)=locked+accounts.filter{it.key(store)==null}.map{CachedLockedChat(it.archive,it.keyFile)}
}
data class CachedChatMessages(val messages:List<ChatMessage>,val months:List<String>,val position:Int,val offset:Int,
                              val monthVersions:Map<String,String> = emptyMap()) {
    /** A separate, small encrypted snapshot can open without decoding history. */
    fun openingWindow(limit:Int = 30):CachedChatMessages {
        if(messages.size<=limit)return this
        val row=(position-1).coerceIn(0,messages.lastIndex)
        val start=(row-limit/3).coerceIn(0,messages.size-limit)
        return copy(messages=messages.subList(start,start+limit).toList(),position=(position-start).coerceIn(0,limit))
    }
}
data class ChatGalleryItem(val attachment: ChatAttachment, val archive: ChatArchive) {
    val id get() = archive.path + "/" + attachment.id

    private val variant: Pair<String, Int> get() {
        if (!archive.isWeChat) return id to 0
        val path = attachment.relativePath.ifEmpty {
            val conversation = attachment.conversationId.ifEmpty { attachment.conversations.firstOrNull { it.isNotEmpty() }.orEmpty() }
            if (conversation.isEmpty()) return id to 0
            "legacy/$conversation/${attachment.name}"
        }
        if (attachment.kind == "image" && attachment.format == "wechat-dat") {
            for ((suffix, rank) in listOf("_h.dat" to 0, "_t.dat" to 2, ".dat" to 1)) {
                if (path.endsWith(suffix)) return archive.path + "/image/" + path.removeSuffix(suffix) to rank
            }
        }
        if (attachment.kind == "video") {
            val ext = path.substringAfterLast('/').substringAfterLast('.', "")
            val suffix = if (ext.isEmpty()) "" else ".$ext"
            val base = path.removeSuffix(suffix)
            if (base.endsWith("_raw")) return archive.path + "/video/" + base.removeSuffix("_raw") + suffix to 0
            return archive.path + "/video/" + path to 1
        }
        return id to 0
    }

    companion object {
        /** Filter the conversation and deletions first; search filenames afterwards. */
        fun preferringOriginals(items: List<ChatGalleryItem>): List<ChatGalleryItem> {
            val candidates = items.filter { it.attachment.kind != "preview" }
            val preferred = mutableMapOf<String, ChatGalleryItem>()
            val previews = mutableSetOf<String>()
            for (item in candidates) {
                val previous = preferred[item.variant.first]
                if (previous == null || compareValuesBy(item, previous,
                        { it.attachment.userFile == null }, { it.variant.second }) < 0) {
                    preferred[item.variant.first] = item
                }
                item.attachment.userFile?.let { original ->
                    for (preview in listOfNotNull(item.attachment.preview, item.attachment.thumbnail)) {
                        if (preview.id != original.id) previews += item.archive.path + "/" + preview.id
                    }
                }
            }
            val seen = mutableSetOf<String>()
            return candidates.filter { item ->
                preferred[item.variant.first]?.id == item.id && item.id !in previews &&
                    item.archive.path + "/" + (item.attachment.userFile?.id ?: item.attachment.id) !in previews &&
                    seen.add(item.id)
            }
        }
    }
}
data class CachedGalleryAccount(val archive:ChatArchive,val attachments:List<ChatAttachment>)
data class CachedChatGallery(val accounts:List<CachedGalleryAccount>) {
    val items=accounts.flatMap{account->account.attachments.map{ChatGalleryItem(it,account.archive)}}.sortedByDescending{it.attachment.time}
}

interface ChatPageCodec<T> {
    fun encode(value:T):JSONObject
    fun decode(value:JSONObject):T
}

/** Parsed pages render immediately. Only authenticated, device-key-encrypted
 * snapshots reach disk; logical names bind them to the account/reset and key.
 * UI reads never wait on the disk lock or JSON serialization. */
object ChatPageCache {
    @Volatile var epoch=0L;private set
    private val memory=LruCache<String,Any>(48)
    private val diskLock=Any()
    private val writes=Mutex()
    private val revision=AtomicLong()
    private val pending=ConcurrentHashMap<String,Long>()
    private val io=CoroutineScope(SupervisorJob()+Dispatchers.IO)
    private fun root(context:Context)=File(context.cacheDir,"chat-pages-v1")
    private fun aad(scope:String,name:String)="chat-pages-v1:$scope:$name".toByteArray()
    private fun file(context:Context,scope:String,name:String)=File(root(context),hex(sha(aad(scope,name)))+".bin")
    private fun memoryKey(scope:String,name:String,epoch:Long)="$epoch:$scope:$name"
    @Suppress("UNCHECKED_CAST")
    fun <T> peek(scope:String,name:String):T?=memory.get(memoryKey(scope,name,epoch)) as? T
    suspend fun <T:Any> load(context:Context,scope:String,name:String,codec:ChatPageCodec<T>):T? {
        peek<T>(scope,name)?.let{return it}
        val expected=epoch
        val value=withContext(Dispatchers.IO){runCatching {
            val bytes=synchronized(diskLock){
                val target=file(context,scope,name)
                if(!target.isFile || CacheRetention.expired(target))return@withContext null
                target.readBytes().also{CacheRetention.touch(target)}
            }
            codec.decode(JSONObject(ChatKeyStore(context).openPage(bytes,aad(scope,name)).toString(Charsets.UTF_8)))
        }.getOrNull()}
        currentCoroutineContext().ensureActive()
        if(expected!=epoch)return null
        if(value!=null)memory.put(memoryKey(scope,name,expected),value)
        return value
    }
    fun <T:Any> save(context:Context,scope:String,name:String,value:T,codec:ChatPageCodec<T>,expected:Long) {
        if(expected!=epoch)return
        val id=memoryKey(scope,name,expected)
        memory.put(id,value)
        val ticket=revision.incrementAndGet();pending[id]=ticket
        io.launch {writes.withLock {
            if(expected!=epoch||pending[id]!=ticket)return@withLock
            runCatching {
                val bytes=ChatKeyStore(context).sealPage(codec.encode(value).toString().toByteArray(),aad(scope,name))
                synchronized(diskLock){
                    if(expected!=epoch||pending[id]!=ticket)return@synchronized
                    val directory=root(context).apply{mkdirs()}
                    val temporary=File(directory,".write-${UUID.randomUUID()}")
                    try {
                        temporary.outputStream().use{it.write(bytes);it.fd.sync()}
                        check(temporary.renameTo(file(context,scope,name)))
                        prune(directory,file(context,scope,name))
                    }finally{temporary.delete()}
                }
            }
        }}
    }
    @Synchronized fun invalidate(){epoch++;memory.evictAll();pending.clear();ChatAvatarImages.clear()}
    fun clearFiles(context:Context):Boolean=synchronized(diskLock){val root=root(context);!root.exists()||root.deleteRecursively()}
    private fun prune(root:File,keep:File) {
        val files=root.listFiles().orEmpty().filter{it.isFile&&!it.name.startsWith('.')}.sortedBy{it.lastModified()}
        var bytes=files.sumOf{it.length()}
        for(file in files)if(file!=keep && (CacheRetention.expired(file)||bytes>512L*1024*1024)){
            val length=file.length();if(file.delete())bytes-=length
        }
    }

    private fun archive(value:ChatArchive)=JSONObject().put("path",value.path)
        .put("key",JSONObject(value.keyFile.raw.toString())).put("index",JSONObject(value.index.raw.toString()))
    private fun archive(value:JSONObject)=ChatArchive(value.getString("path"),DriveObject(value.getJSONObject("key"),"backups"),DriveObject(value.getJSONObject("index"),"backups"))
    private fun keyFile(value:ChatCrypto.KeyFile)=JSONObject().put("version",1).put("kdf","pbkdf2-sha256")
        .put("iterations",value.iterations).put("salt",value.salt).put("check",value.check)
    private fun keyFile(value:JSONObject)=ChatCrypto.keyFile(value.toString().toByteArray())
    private fun base64(value:ByteArray)=Base64.encodeToString(value,Base64.NO_WRAP)
    private fun index(rows:List<ChatSummary>):JSONObject {
        val images=JSONObject()
        rows.firstOrNull()?.senderAvatars?.forEach{(id,image)->images.put(id,base64(image))}
        rows.firstOrNull()?.ownerAvatar?.let{images.put("__cache_owner",base64(it))}
        return JSONObject().put("version",1).put("owner_id","__cache_owner").put("avatars",images)
            .put("conversations",JSONArray(rows.map{row->JSONObject().put("id",row.id).put("name",row.name).put("is_room",row.isRoom)
                .put("last_time",row.lastTime?.toString()).put("last_preview",row.lastPreview).put("messages",row.messages)
                .put("months",JSONArray(row.months)).also{objectValue->row.avatar?.let{objectValue.put("avatar",base64(it))}}}))
    }
    val lists=object:ChatPageCodec<CachedChatList> {
        override fun encode(value:CachedChatList)=JSONObject().put("archives",JSONArray(value.archives.map{archive(it)}))
            .put("accounts",JSONArray(value.accounts.map{JSONObject().put("archive",archive(it.archive)).put("key",keyFile(it.keyFile))
                .put("tag",it.keyTag).put("index",index(it.chats))}))
            .put("locked",JSONArray(value.locked.map{JSONObject().put("archive",archive(it.archive)).put("key",keyFile(it.keyFile))}))
        override fun decode(value:JSONObject)=CachedChatList(value.rows("archives").map{archive(it)},
            value.rows("accounts").map{entry->val archive=archive(entry.getJSONObject("archive"));CachedChatAccount(archive,keyFile(entry.getJSONObject("key")),entry.getString("tag"),
                ChatArchives.summaries(entry.getJSONObject("index").toString().toByteArray(),archive))},
            value.rows("locked").map{CachedLockedChat(archive(it.getJSONObject("archive")),keyFile(it.getJSONObject("key")))}).preparedAvatars()
    }
    private fun attachment(value:ChatAttachment):JSONObject=JSONObject().put("id",value.id).put("name",value.name).put("kind",value.kind).put("format",value.format)
        .put("size",value.size).put("sha256",value.sha256).put("conversation_id",value.conversationId).put("conversation_ids",JSONArray(value.conversations))
        .put("time",value.time).put("original_name",value.originalName).put("original_extension",value.originalExtension).put("mime_type",value.mimeType)
        .put("parts",JSONArray(value.parts.map{JSONObject().put("file",it.file).put("offset",it.offset).put("size",it.size)}))
        .put("relative_path", value.relativePath)
        .also { objectValue ->
            value.preview?.let { objectValue.put("preview", attachment(it)) }
            value.thumbnail?.let { objectValue.put("thumbnail", attachment(it)) }
        }
    val messages:ChatPageCodec<CachedChatMessages> = object:ChatPageCodec<CachedChatMessages> {
        override fun encode(value:CachedChatMessages)=JSONObject().put("months",JSONArray(value.months)).put("position",value.position).put("offset",value.offset)
            .put("month_versions",JSONObject(value.monthVersions))
            .put("messages",JSONArray(value.messages.map{row->JSONObject().put("time",row.time?.toString()).put("from_me",row.fromMe).put("sender",row.sender)
                .put("type",row.type).put("text",row.text).put("sender_id",row.senderId).put("cache_id",row.id).also{objectValue->row.attachment?.let{objectValue.put("attachment",attachment(it))}}
                .also{objectValue->row.items?.let{items->objectValue.put("items",JSONArray(items.map{item->JSONObject().put("kind",item.kind).put("text",item.text).put("name",item.name)
                    .also{block->item.attachment?.let{block.put("attachment",attachment(it))}}}))}}}))
        override fun decode(value:JSONObject)=CachedChatMessages(ChatArchives.messages(value.toString().toByteArray()),
            value.getJSONArray("months").let{array->(0 until array.length()).map{array.getString(it)}},value.optInt("position"),value.optInt("offset"),
            value.optJSONObject("month_versions")?.let{versions->versions.keys().asSequence().associateWith{versions.getString(it)}}.orEmpty())
    }
    val gallery=object:ChatPageCodec<CachedChatGallery> {
        override fun encode(value:CachedChatGallery)=JSONObject().put("accounts",JSONArray(value.accounts.map{JSONObject().put("archive",archive(it.archive)).put("attachments",JSONArray(it.attachments.map{attachment(it)}))}))
        override fun decode(value:JSONObject)=CachedChatGallery(value.rows("accounts").map{CachedGalleryAccount(archive(it.getJSONObject("archive")),it.rows("attachments").map(ChatAttachment::from))})
    }
}
