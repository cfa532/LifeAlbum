package uk.inoku.lifedrive.core

import android.content.Context
import android.util.LruCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.security.MessageDigest

/** Immutable encrypted packs are coalesced and cached. Plaintext files are
 * exposed only after every part and the complete source checksum verify. */
object ChatAttachmentFiles {
    private val locks=Array(64){Mutex()}
    private val packLocks=Array(64){Mutex()}
    private val packs=object:LruCache<String,ByteArray>(64*1024*1024){override fun sizeOf(key:String,value:ByteArray)=value.size}
    private fun lock(locks:Array<Mutex>,token:String)=locks[(token.hashCode() and Int.MAX_VALUE)%locks.size]

    suspend fun file(context:Context,identity:Credential,item:ChatAttachment,archive:ChatArchive,key:ByteArray,progress:((Long,Long)->Unit)?=null):File=withContext(Dispatchers.IO){
        val generation=ContentReset.generation(context,identity)
        val localGeneration=MediaLocalFiles.generation
        val scope="${identity.scope}:$generation:$localGeneration:${archive.path}:${hex(sha(key))}"
        val token=hex(sha("$scope:${item.id}:${item.sha256}".toByteArray()))
        lock(locks,token).withLock {
            fun checkIdentity(){
                check(IdentityStore(context).load()?.scope==identity.scope){L("This file belongs to another identity.")}
                if(generation!=ContentReset.generation(context,identity)||localGeneration!=MediaLocalFiles.generation)throw ContentResetException()
            }
            checkIdentity()
            check(item.size>=0 && item.sha256.matches(Regex("[a-f0-9]{64}"))){L("Invalid file range.")}
            val directory=File(context.cacheDir,"drive-${identity.scope}/chat-$token").apply{mkdirs()}
            val target=File(directory,validName(item.fileName))
            val marker=File(directory,".verified.sha256")
            if(target.isFile && target.length()==item.size && marker.isFile && marker.readText()==item.sha256 && !CacheRetention.expired(target)){
                CacheRetention.touch(target);progress?.invoke(item.size,item.size);return@withLock target
            }
            val temporary=File(directory,".restore-${java.util.UUID.randomUUID()}")
            try {
                val digest=MessageDigest.getInstance("SHA-256");var offset=0L
                progress?.invoke(0,item.size)
                val client=DriveClient(context,identity,"backups")
                temporary.outputStream().use { output->
                    for(part in item.parts){
                        currentCoroutineContext().ensureActive();checkIdentity()
                        check(part.file.matches(Regex("media/[a-f0-9]{64}\\.bin"))&&part.offset>=0&&part.size>0){L("Invalid file range.")}
                        val body=pack(client,archive,key,part.file,scope)
                        check(part.offset<=body.size && part.size.toLong()<=body.size-part.offset && offset<=item.size && part.size.toLong()<=item.size-offset){L("Invalid file range.")}
                        output.write(body,part.offset.toInt(),part.size);digest.update(body,part.offset.toInt(),part.size);offset+=part.size
                        progress?.invoke(offset,item.size)
                    }
                    output.flush();output.fd.sync()
                }
                check(offset==item.size && hex(digest.digest())==item.sha256){L("This attachment could not be verified. Download it again.")}
                currentCoroutineContext().ensureActive();checkIdentity()
                check(temporary.renameTo(target)){L("Incomplete file range")}
                marker.writeText(item.sha256);CacheRetention.touch(target)
                MediaLocalFiles.prune(context,identity,target)
                target
            }finally{temporary.delete()}
        }
    }

    /** Local-only probe for an already verified restore; never downloads. */
    suspend fun cachedFile(context:Context,identity:Credential,item:ChatAttachment,archive:ChatArchive,key:ByteArray):File?=withContext(Dispatchers.IO){
        val generation=ContentReset.generation(context,identity)
        val localGeneration=MediaLocalFiles.generation
        val scope="${identity.scope}:$generation:$localGeneration:${archive.path}:${hex(sha(key))}"
        val token=hex(sha("$scope:${item.id}:${item.sha256}".toByteArray()))
        val target=File(File(context.cacheDir,"drive-${identity.scope}/chat-$token"),validName(item.fileName))
        val marker=File(target.parentFile,".verified.sha256")
        if(target.isFile && target.length()==item.size && marker.isFile && marker.readText()==item.sha256 && !CacheRetention.expired(target)){
            CacheRetention.touch(target);target
        }else null
    }

    private suspend fun pack(client:DriveClient,archive:ChatArchive,key:ByteArray,name:String,scope:String):ByteArray {
        val token="$scope:$name"
        packs.get(token)?.let{return it}
        return lock(packLocks,token).withLock {
            packs.get(token)?.let{return@withLock it}
            val item=client.backupObject(archive.path+"/"+name+".enc")?:error(L("This file is not in the backup yet."))
            ChatArchives.open(client,item,name,key,name).also{packs.put(token,it)}
        }
    }
}
