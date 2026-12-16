package uk.inoku.lifedrive.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.Image
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.clickable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.shape.GenericShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.withLink
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.viewinterop.AndroidView
import android.content.Intent
import android.content.ClipData
import android.media.MediaPlayer
import android.net.Uri
import android.widget.VideoView
import android.widget.MediaController
import androidx.core.content.FileProvider
import java.io.File
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import uk.inoku.lifedrive.core.*
import java.time.LocalDate
import java.time.Duration
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/** Every backed-up conversation of one chat app, most recent first. */
@Composable fun ChatListScreen(model: AppModel, app: ChatApp, back: () -> Unit) {
    val pageScope="${model.identity?.scope}:${model.contentGeneration}"
    val pageName="list:"+app.folder
    val cacheEpoch=ChatPageCache.epoch
    val account="$pageScope:$cacheEpoch:${app.folder}"
    val store=remember(account){ChatKeyStore(model.context)}
    val initial=remember(account){ChatPageCache.peek<CachedChatList>(pageScope,pageName)}
    val initialAccounts=remember(account){initial?.unlocked(store).orEmpty()}
    var cachedList by remember(account){mutableStateOf(initial)}
    var restored by remember(account){mutableStateOf(initial!=null)}
    val cachedArchives = remember(app,model.backups){ChatArchives.archives(app, model.backups)}
    var discoveredArchives by remember(account) { mutableStateOf<List<ChatArchive>?>(initial?.archives) }
    var discovering by remember(account) { mutableStateOf(true) }
    var discoveryFailure by remember(account) { mutableStateOf<String?>(null) }
    val archives = discoveredArchives ?: cachedArchives
    // Reload when an archive is added, removed or replaced.
    val loadKey = archives.joinToString("|") { it.path + ":" + it.index.cid + ":" + it.keyFile.cid }
    var chats by remember(account) { mutableStateOf(initialAccounts.flatMap{it.chats}) }
    var keys by remember(account) { mutableStateOf(initialAccounts.mapNotNull{entry->entry.key(store)?.let{entry.archive.path to it}}.toMap()) }
    var locked by remember(account) { mutableStateOf(initial?.lockedAccounts(store).orEmpty().map{it.archive to it.keyFile}) }
    var unlocking by remember(account) { mutableStateOf<Pair<ChatArchive, ChatCrypto.KeyFile>?>(null) }
    var loaded by remember(account) { mutableStateOf(initial!=null) }
    var failure by remember(account) { mutableStateOf<String?>(null) }
    var query by remember(account) { mutableStateOf("") }
    var reload by remember(account) { mutableIntStateOf(0) }
    var open by remember(account) { mutableStateOf<ChatSummary?>(null) }
    var pendingDelete by remember(account){mutableStateOf<ChatSummary?>(null)}
    var deleting by remember(account){mutableStateOf(false)}
    val deleteScope=rememberCoroutineScope()
    var searching by remember(account) { mutableStateOf(false) }
    val searchFocus = remember { FocusRequester() }
    fun apply(snapshot:CachedChatList){
        cachedList=snapshot;discoveredArchives=snapshot.archives
        val accounts=snapshot.unlocked(store)
        chats=accounts.flatMap{it.chats};keys=accounts.mapNotNull{entry->entry.key(store)?.let{entry.archive.path to it}}.toMap()
        locked=snapshot.lockedAccounts(store).map{it.archive to it.keyFile};loaded=true
    }
    LaunchedEffect(account){
        if(!restored){
            ChatPageCache.load(model.context,pageScope,pageName,ChatPageCache.lists)?.let{apply(it)}
            currentCoroutineContext().ensureActive();restored=true
        }
    }

    // A load that failed while Offline left no error; read again once the node answers.
    var sawOffline by remember(account) { mutableStateOf(false) }
    LaunchedEffect(NodeConnection.offline) {
        if (NodeConnection.offline) sawOffline = true
        else if (sawOffline) { sawOffline = false; if (restored) reload++ }
    }

    val cachedKey = cachedArchives.joinToString("|") { it.path + ":" + it.index.cid }
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(account, cachedKey, reload,restored) {
        if(!restored)return@LaunchedEffect
        // Again on every return to the app: a backup may have arrived while it was
        // away, and a newer index reloads the list.
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            discovering = true
            try {
                discoveredArchives = model.client("backups").chatArchives(app)
                discoveryFailure = null
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { discoveryFailure = chatFailure(e) }
            finally { discovering = false }
        }
    }

    LaunchedEffect(account,loadKey,reload,restored){
        if(!restored)return@LaunchedEffect
        failure=null
        if(chats.isEmpty()&&locked.isEmpty())loaded=false
        val accounts=mutableListOf<CachedChatAccount>();val blocked=mutableListOf<CachedLockedChat>()
        val indexes=mutableMapOf<String,Pair<ByteArray,ByteArray>>()
        val client=runCatching{model.client("backups")}.getOrNull()?:return@LaunchedEffect
        for(archive in archives){
            try {
                val file=ChatCrypto.keyFile(ChatArchives.read(client,archive.keyFile))
                val key=store.load(file.salt)
                if(key==null){blocked+=CachedLockedChat(archive,file);continue}
                val data=ChatArchives.open(client,archive.index,"index.json",key)
                val held=cachedList?.accounts?.firstOrNull{it.archive.path==archive.path}?.chats?.firstOrNull()?.senderAvatars.orEmpty()
                val rows=ChatArchives.loadSummaries(data,archive,client,held)
                accounts+=CachedChatAccount(archive,file,hex(sha(key)),rows)
                indexes[archive.path]=data to key
            }catch(e:CancellationException){throw e}
            catch(e:Exception){
                failure=chatFailure(e)
                cachedList?.accounts?.firstOrNull{it.archive.path==archive.path&&it.key(store)!=null}?.let{accounts+=it}
                    ?:cachedList?.locked?.firstOrNull{it.archive.path==archive.path}?.let{blocked+=it}
            }
        }
        // Puts loaded accounts on screen and into the page cache. False when the
        // page they were loaded for is gone.
        suspend fun show():Boolean{
            currentCoroutineContext().ensureActive()
            if(pageScope!="${model.identity?.scope}:${model.contentGeneration}"||cacheEpoch!=ChatPageCache.epoch)return false
            val current=accounts.toList()
            val snapshot=withContext(Dispatchers.Default){CachedChatList(archives,current,blocked).preparedAvatars()}
            currentCoroutineContext().ensureActive()
            if(cacheEpoch!=ChatPageCache.epoch)return false
            val discovered=discoveredArchives;apply(snapshot);discoveredArchives=discovered
            ChatPageCache.save(model.context,pageScope,pageName,snapshot,ChatPageCache.lists,cacheEpoch)
            return true
        }
        if(!show())return@LaunchedEffect
        // The chats are on screen; new avatars follow.
        for((position,entry) in accounts.toList().withIndex()){
            val (data,key)=indexes[entry.archive.path]?:continue
            try {
                val images=ChatArchives.loadAvatars(data,entry.archive,key,client)?:continue
                val updated=withContext(Dispatchers.Default){
                    val held=entry.chats.firstOrNull()?.senderAvatars.orEmpty()
                    if(images.size==held.size&&images.all{(id,image)->held[id]?.contentEquals(image)==true})return@withContext null
                    val shown=entry.chats.mapTo(HashSet()){it.id}
                    entry.copy(chats=ChatArchives.summaries(data,entry.archive,images).filter{it.id in shown})
                }?:continue
                accounts[position]=updated
                if(!show())return@LaunchedEffect
            }catch(e:CancellationException){throw e}
            catch(e:Exception){failure=chatFailure(e)}
        }
    }

    open?.let { chat ->
        val key = keys[chat.archive.path]
        if (key != null) { ChatScreen(model, chat, key) { open = null }; return }
    }
    BackHandler { if (searching) { query = ""; searching = false } else back() }
    val term = query.trim()
    val identity=model.identity
    val cutoffs=archives.associate{it.path to (identity?.let{id->ChatDeletions.cached(id,model.context,it.path)}?:emptyMap())}
    val shown = remember(chats,term,cutoffs,identity){
        if(identity==null)emptyList() else chats.filter{row->
            val cutoff=cutoffs[row.archive.path]?.get(row.id)?:0L
            cutoff==0L || (row.lastTime?.toEpochSecond()?:0)>cutoff
        }.sortedByDescending { it.lastTime }.filter {
            term.isEmpty() || it.name.contains(term, ignoreCase = true) || it.lastPreview.contains(term, ignoreCase = true)
        }
    }
    Column {
        PageBar(app.label, back,actions={IconButton(onClick={searching=true}){Icon(Icons.Outlined.Search,L("Search chats"))}})
        if (searching) {
            OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).focusRequester(searchFocus),
                placeholder = { Text(L("Search chats")) }, leadingIcon = { Icon(Icons.Outlined.Search, null) }, singleLine = true,
                trailingIcon = { IconButton(onClick = { query = ""; searching = false }) { Icon(Icons.Outlined.Close, L("Cancel")) } })
            LaunchedEffect(Unit) { searchFocus.requestFocus() }
        }
        failure?.let { Note(it, error = true) }
        discoveryFailure?.let { Note(it, error = true) }
        when {
            (!loaded || discovering) && chats.isEmpty() && locked.isEmpty() -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            archives.isEmpty() && discoveryFailure == null && !NodeConnection.offline -> EmptyState(L("No {0} chats backed up", app.label),
                L("Chats are backed up from a computer where {0} is installed. They appear here after the first backup.", app.label), Icons.Outlined.Forum)
            else -> LazyColumn(Modifier.fillMaxSize()) {
                if (locked.isNotEmpty()) {
                    items(locked, key = { it.first.path }) { entry ->
                        ListItem(headlineContent = { Text(L("Enter the chat backup password")) },
                            supportingContent = { Text(entry.first.path.split('/').getOrNull(1).orEmpty()) },
                            leadingContent = { Icon(Icons.Outlined.Lock, null) },
                            modifier = Modifier.clickable { unlocking = entry })
                    }
                    item { Note(L("Chats are encrypted on the computer with the password you chose there. This phone keeps the key in secure storage.")) }
                }
                if (term.isNotEmpty() && shown.isEmpty()) item { EmptyState(L("No results"), L("No chats match “{0}”.", term), Icons.Outlined.Search) }
                items(shown, key = { it.archive.path + "/" + it.id }) { chat -> ChatRow(chat,cachedList?.rowAvatars?.get(chat.archive.path+"/"+chat.id),onDelete=if(app==ChatApp.WeChat)({if(!deleting)pendingDelete=chat})else null) { open = chat } }
            }
        }
    }
    pendingDelete?.let{chat->
        AlertDialog(onDismissRequest={if(!deleting)pendingDelete=null},title={Text(L("Delete backed-up chat?"))},
            text={Text(L("Delete the existing backup of “{0}”? It will be removed from all devices of this LePan account. Future backups will include only new messages. The original chat in WeChat is unchanged.",chat.name))},
            confirmButton={TextButton(enabled=!deleting,onClick={
                deleting=true
                deleteScope.launch{
                    val identity=model.identity?.scope
                    try{withContext(Dispatchers.IO){ChatDeletions.delete(model.client("backups"),model.context,chat)}
                        if(model.identity?.scope==identity){chats=chats.filterNot{it.archive.path==chat.archive.path&&it.id==chat.id};reload++}
                    }catch(e:CancellationException){throw e}catch(e:Exception){failure=chatFailure(e)}
                    finally{deleting=false;pendingDelete=null}
                }
            }){Text(L("Delete"))}},dismissButton={TextButton(enabled=!deleting,onClick={pendingDelete=null}){Text(L("Cancel"))}})
    }
    unlocking?.let { (archive, file) ->
        ChatPasswordDialog(archive.path.split('/').getOrNull(1).orEmpty(), file, dismiss = { unlocking = null }) { key ->
            store.save(file.salt, key); unlocking = null; reload++
        }
    }
}

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable private fun ChatRow(chat: ChatSummary,cachedAvatar:Bitmap?,onDelete:(()->Unit)?=null, open: () -> Unit) {
    val ready=remember(chat.avatar,cachedAvatar){cachedAvatar?:chat.avatar?.let(ChatAvatarImages::cached)}
    val decoded by produceState<Bitmap?>(ready,chat.avatar,cachedAvatar){
        value=ready?:withContext(Dispatchers.Default){chat.avatar?.let(ChatAvatarImages::image)}
    }
    val avatar=ready?:decoded
    Row(Modifier.fillMaxWidth().combinedClickable(onClick = open,onLongClick=onDelete).padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(44.dp).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.15f), CircleShape), contentAlignment = Alignment.Center) {
            if (avatar != null) Image(avatar!!.asImageBitmap(), null, Modifier.fillMaxSize().clip(CircleShape), contentScale = ContentScale.Crop)
            else if (chat.isRoom) Icon(Icons.Outlined.Groups, null, tint = MaterialTheme.colorScheme.primary)
            else Text(chat.name.take(1), style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.primary)
        }
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(chat.name, Modifier.weight(1f), fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                chat.lastTime?.let { Text(ChatDates.short(it), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            Text(chat.lastPreview, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable private fun ChatPasswordDialog(label: String, file: ChatCrypto.KeyFile, dismiss: () -> Unit, unlocked: (ByteArray) -> Unit) {
    var password by remember { mutableStateOf("") }
    var checking by remember { mutableStateOf(false) }
    var wrong by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun check() {
        if (password.isEmpty() || checking) return
        checking = true; wrong = false
        scope.launch {
            // 600,000 PBKDF2 rounds: keep them off the main thread.
            val key = withContext(Dispatchers.Default) { ChatCrypto.key(password, file) }
            checking = false
            if (key != null) unlocked(key) else wrong = true
        }
    }
    AlertDialog(onDismissRequest = dismiss, title = { Text(L("Chat backup password")) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(password, { password = it }, label = { Text(L("Password")) }, singleLine = true,
                visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password))
            Text(if (wrong) L("That password is incorrect. Passwords are case-sensitive.") else label,
                color = if (wrong) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall)
            if (checking) LinearProgressIndicator(Modifier.fillMaxWidth())
        }
    }, confirmButton = { TextButton(onClick = ::check, enabled = password.isNotEmpty() && !checking) { Text(L("Unlock")) } },
        dismissButton = { TextButton(onClick = dismiss) { Text(L("Cancel")) } })
}

private data class OpenedChatMonth(val month:String,val version:String,val data:ByteArray)

/** Show one screen first; restore/decode the rest without blocking that screen. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun ChatScreen(model: AppModel, chat: ChatSummary, key: ByteArray, back: () -> Unit) {
    BackHandler(onBack = back)
    val pageScope="${model.identity?.scope}:${model.contentGeneration}"
    val pageName="messages:${chat.archive.path}:${chat.id}:${hex(sha(key))}"
    val cacheEpoch=ChatPageCache.epoch
    val pageID="$pageScope:$pageName:$cacheEpoch"
    val openingName="$pageName:opening-v1"
    val initial=remember(pageID){ChatPageCache.peek<CachedChatMessages>(pageScope,pageName)}
    val opening=remember(pageID){ChatPageCache.peek<CachedChatMessages>(pageScope,openingName)?:initial?.openingWindow()}
    val cachedCutoff=remember(pageID){model.identity?.let{ChatDeletions.cached(it,model.context,chat.archive.path)[chat.id]}?:0L}
    fun visible(rows:List<ChatMessage>,cutoff:Long)=if(cutoff==0L)rows else rows.filter{(it.time?.toEpochSecond()?:0)>cutoff}
    var initialized by remember(pageID){mutableStateOf(false)}
    var historyComplete by remember(pageID){mutableStateOf(false)}
    var messages by remember(pageID){mutableStateOf(visible(opening?.messages.orEmpty(),cachedCutoff))}
    var loadedMonthNames by remember(pageID){mutableStateOf(opening?.months.orEmpty())}
    var monthVersions by remember(pageID){mutableStateOf(opening?.monthVersions.orEmpty())}
    val monthPages=remember(pageID){mutableMapOf<String,List<ChatMessage>>()}
    var appliedCutoff by remember(pageID){mutableLongStateOf(cachedCutoff)}
    val messageReads=remember(pageID) { Mutex() }
    var loadingHistoryByPull by remember(pageID){mutableStateOf(false)}
    var loadingNewerByPull by remember(pageID){mutableStateOf(false)}
    var refreshCompletion by remember(pageID){mutableStateOf<CompletableDeferred<Unit>?>(null)}
    var loading by remember(pageID) { mutableStateOf(true) }
    var failure by remember(pageID) { mutableStateOf<String?>(null) }
    val list = rememberLazyListState((opening?.position?:0).coerceAtMost(messages.size),opening?.offset?:0)
    var avatarSource by remember(chat.id, chat.archive.path) { mutableStateOf(chat) }
    // An index whose avatar file is still to be read.
    var avatarIndex by remember(chat.id, chat.archive.path) { mutableStateOf<ByteArray?>(null) }
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()
    val dark = isSystemInDarkTheme()
    val canvas = if (dark) Color(0xFF111111) else Color(0xFFEDEDED)
    var menu by remember { mutableStateOf(false) }
    var attachments by remember{mutableStateOf(false)}
    var searching by remember{mutableStateOf(false)}
    var positionedInitial by remember(pageID){mutableStateOf(opening?.messages?.isNotEmpty()==true)}
    // The newest message shown when the chat opened. Messages after it, loaded
    // while opening, move the chat to its end once; with none, it stays put.
    var openingLast by remember(pageID){mutableStateOf(opening?.messages?.lastOrNull())}
    var openingSettled by remember(pageID){mutableStateOf(false)}
    fun currentPage()=pageScope=="${model.identity?.scope}:${model.contentGeneration}" && cacheEpoch==ChatPageCache.epoch
    fun rememberMessages(position:Int=list.firstVisibleItemIndex,offset:Int=list.firstVisibleItemScrollOffset){
        if(!currentPage())return
        val snapshot=CachedChatMessages(messages,loadedMonthNames,position,offset,monthVersions)
        ChatPageCache.save(model.context,pageScope,openingName,snapshot.openingWindow(),ChatPageCache.messages,cacheEpoch)
        // Never overwrite complete history with the small opening snapshot.
        if(historyComplete)ChatPageCache.save(model.context,pageScope,pageName,snapshot,ChatPageCache.messages,cacheEpoch)
    }
    suspend fun scrollToBottom() {
        if (messages.isEmpty()) return
        list.scrollToItem(messages.size)
        val layout = list.layoutInfo
        val last = layout.visibleItemsInfo.lastOrNull() ?: return
        val remaining = last.offset + last.size + layout.afterContentPadding - layout.viewportEndOffset
        if (remaining > 0) list.scrollBy(remaining.toFloat())
    }
    suspend fun publishRows(rows:List<ChatMessage>,position:Int?=null,offset:Int=0):Pair<Int,Int>{
        val anchor=messages.getOrNull(list.firstVisibleItemIndex-1)
        val anchorOffset=list.firstVisibleItemScrollOffset
        val atBottom=positionedInitial && list.layoutInfo.visibleItemsInfo.isNotEmpty() && !list.canScrollForward
        val anchorIndex=if(position!=null || anchor==null)-1 else withContext(Dispatchers.Default){
            rows.indexOfFirst{it.id==anchor.id}.takeIf{it>=0}?:rows.indexOfFirst{
                it.time==anchor.time && it.fromMe==anchor.fromMe && it.sender==anchor.sender && it.type==anchor.type && it.text==anchor.text && it.attachment?.id==anchor.attachment?.id
            }
        }
        val shown=openingLast
        val arrived=!openingSettled && shown!=null && rows.isNotEmpty() && withContext(Dispatchers.Default){
            // Message IDs carry no order, so "newer" means rows after the one shown last.
            val at=rows.indexOfLast{it.id==shown.id}
            if(at>=0)at<rows.lastIndex else rows.last().time?.let{time->shown.time?.let{time.isAfter(it)}}==true
        }
        currentCoroutineContext().ensureActive()
        if(!currentPage())throw CancellationException()
        if(!openingSettled && (shown==null || arrived))openingLast=rows.lastOrNull()
        val target=when{
            position!=null->position.coerceIn(0,rows.size) to offset
            !positionedInitial || atBottom || arrived->rows.size to 0
            anchorIndex>=0->anchorIndex+1 to anchorOffset
            else->0 to anchorOffset
        }
        messages=rows
        list.requestScrollToItem(target.first,target.second)
        positionedInitial=rows.isNotEmpty()
        return target
    }
    DisposableEffect(pageID){onDispose{rememberMessages()}}
    fun earlierMonth():String? {
        if(!historyComplete)return null
        val oldest=loadedMonthNames.minOrNull()
        return avatarSource.months.firstOrNull{it !in loadedMonthNames && (oldest==null || it<oldest)}
    }
    suspend fun refreshIndex():Long {
        val client=model.client("backups")
        val cutoff=ChatDeletions.read(client,model.context,chat.archive.path)[chat.id]?:0L
        if(cutoff!=appliedCutoff){
            val previous=messages
            val position=publishRows(withContext(Dispatchers.Default){visible(previous,cutoff)})
            appliedCutoff=cutoff
            rememberMessages(position.first,position.second)
        }
        val index=client.backupObject(chat.archive.path+"/index.json.enc")?:error(L("This file is not in the backup yet."))
        if(index.cid.isNotEmpty() && index.cid==avatarSource.archive.index.cid)return cutoff
        val archive=chat.archive.copy(index=index)
        val data=ChatArchives.open(client,index,"index.json",key)
        val updated=ChatArchives.loadSummaries(data,archive,client,avatarSource.senderAvatars).firstOrNull{it.id==chat.id}
        currentCoroutineContext().ensureActive()
        if(!currentPage())throw CancellationException()
        if(updated!=null){avatarSource=updated;avatarIndex=data}
        return ChatDeletions.cached(client.identity,model.context,chat.archive.path)[chat.id]?:cutoff
    }
    // Avatars follow the messages, so their file never holds messages back.
    suspend fun refreshAvatars() {
        val data=avatarIndex?:return
        val source=avatarSource
        try {
            val images=ChatArchives.loadAvatars(data,source.archive,key,model.client("backups"))
            val updated=images?.let{withContext(Dispatchers.Default){ChatArchives.summaries(data,source.archive,it).firstOrNull{row->row.id==chat.id}}}
            currentCoroutineContext().ensureActive()
            // A newer index read meanwhile names its own avatars.
            if(!currentPage() || avatarIndex!==data)return
            if(updated!=null)avatarSource=updated
            avatarIndex=null
        }catch(e:CancellationException){throw e}
        catch(e:Exception){failure=chatFailure(e)}
    }
    suspend fun loadMonth() = messageReads.withLock {
        if(!initialized || !historyComplete)return@withLock
        loading=true;failure=null
        try {
            val cutoff=refreshIndex()
            val month=earlierMonth()?:return@withLock
            val name=ChatArchives.monthName(avatarSource,month)
            val client=model.client("backups")
            val item=client.backupObject(chat.archive.path+"/"+name+".enc")
                ?:error(L("This month of the chat is not in the backup listing. Pull to refresh Synced devices."))
            val data=ChatArchives.open(client,item,name,key)
            val earlier=withContext(Dispatchers.Default){ChatArchives.messages(data,month)}
            currentCoroutineContext().ensureActive()
            if(!currentPage())return@withLock
            val previous=messages
            val position=publishRows(withContext(Dispatchers.Default){visible(earlier+previous,cutoff)})
            monthPages[month]=earlier;monthVersions=monthVersions+(month to item.cid);appliedCutoff=cutoff
            loadedMonthNames=loadedMonthNames+month
            rememberMessages(position.first,position.second)
        }catch(e:CancellationException){throw e}
        catch(e:Exception){failure=chatFailure(e)}
        finally{loading=false}
    }
    suspend fun refreshChat() {
        if(!initialized)return
        refreshCompletion?.let{it.await();return}
        val completion=CompletableDeferred<Unit>();refreshCompletion=completion
        try {
            // A pull waits for an earlier-month read rather than being dropped.
            messageReads.withLock {
                loading=true
                try {
                    val cutoff=refreshIndex()
                    val oldest=loadedMonthNames.minOrNull()?:avatarSource.months.firstOrNull().orEmpty()
                    val months=avatarSource.months.filter{it>=oldest}
                    val client=model.client("backups")
                    val pages=mutableMapOf<String,List<ChatMessage>>()
                    val versions=mutableMapOf<String,String>()
                    var changed=!historyComplete || months!=loadedMonthNames || cutoff!=appliedCutoff
                    for(month in months){
                        val name=ChatArchives.monthName(avatarSource,month)
                        val item=client.backupObject(chat.archive.path+"/"+name+".enc")?:error(L("This file is not in the backup yet."))
                        val cached=monthPages[month]?.takeIf{item.cid.isNotEmpty() && monthVersions[month]==item.cid}
                        pages[month]=if(cached!=null)cached else{
                            changed=true
                            val data=ChatArchives.open(client,item,name,key)
                            withContext(Dispatchers.Default){ChatArchives.messages(data,month)}
                        }
                        versions[month]=item.cid
                    }
                    currentCoroutineContext().ensureActive()
                    if(!currentPage())return@withLock
                    if(changed){
                        val refreshed=withContext(Dispatchers.Default){visible(months.asReversed().flatMap{pages.getValue(it)},cutoff)}
                        val position=publishRows(refreshed)
                        monthPages.clear();monthPages.putAll(pages);monthVersions=versions;loadedMonthNames=months;appliedCutoff=cutoff;historyComplete=true
                        rememberMessages(position.first,position.second)
                    }
                    failure=null
                }catch(e:CancellationException){throw e}
                catch(e:Exception){failure=chatFailure(e)}
                // The first refresh after opening is the last load that may move
                // the chat to newly arrived messages; later ones keep the place.
                finally{loading=false;openingSettled=true}
            }
        }finally{completion.complete(Unit);if(refreshCompletion===completion)refreshCompletion=null}
    }
    suspend fun openNewestMonth():OpenedChatMonth?{
        val month=avatarSource.months.firstOrNull()?:return null
        val client=model.client("backups")
        val name=ChatArchives.monthName(avatarSource,month)
        val item=client.backupObject(chat.archive.path+"/"+name+".enc")?:error(L("This file is not in the backup yet."))
        val data=ChatArchives.open(client,item,name,key)
        currentCoroutineContext().ensureActive()
        if(!currentPage())throw CancellationException()
        return OpenedChatMonth(month,item.cid,data)
    }
    LaunchedEffect(pageID){
        loading=true
        try{
            var position=list.firstVisibleItemIndex to list.firstVisibleItemScrollOffset
            var preview=opening
            var newest:OpenedChatMonth?=null
            var saved=initial
            if(preview==null){
                preview=ChatPageCache.load(model.context,pageScope,openingName,ChatPageCache.messages)
                if(preview!=null){
                    loadedMonthNames=preview.months;monthVersions=preview.monthVersions
                    publishRows(visible(preview.messages,cachedCutoff),preview.position,preview.offset)
                    // Give the opening screen a frame before restoring large history.
                    withFrameNanos{}
                    withFrameNanos{}
                }
            }
            // Messages already on this phone show before the node is asked. A chat
            // last opened before the opening snapshot existed has only its full
            // history cached; asking the node first left it on a spinner for as
            // long as a busy node took to answer.
            if(saved==null)saved=ChatPageCache.load(model.context,pageScope,pageName,ChatPageCache.messages)
            if(preview==null && saved==null){
                newest=openNewestMonth()
                val opened=newest
                if(opened!=null){
                    val latest=withContext(Dispatchers.Default){visible(ChatArchives.latestMessages(opened.data,opened.month,30),cachedCutoff)}
                    position=publishRows(latest)
                    loadedMonthNames=listOf(opened.month);monthVersions=mapOf(opened.month to opened.version)
                    preview=CachedChatMessages(latest,loadedMonthNames,position.first,position.second,monthVersions)
                    rememberMessages(position.first,position.second)
                    withFrameNanos{}
                    withFrameNanos{}
                }
            }
            val complete=saved
            // An interrupted write can leave an opening snapshot newer than the
            // full cache. Do not replace it with older history.
            val newestMatches=newest?.let{it.version.isNotEmpty() && complete?.monthVersions?.get(it.month)==it.version}?:false
            if(complete!=null && (preview==null || newestMatches || (preview.months==complete.months && preview.monthVersions==complete.monthVersions))){
                val restoredRows=withContext(Dispatchers.Default){visible(complete.messages,cachedCutoff)}
                val pages=withContext(Dispatchers.Default){complete.messages.filter{it.id.substringBefore(':') in complete.months}.groupBy{it.id.substringBefore(':')}}
                loadedMonthNames=complete.months;monthVersions=complete.monthVersions;monthPages.putAll(pages)
                position=publishRows(restoredRows,if(messages.isEmpty())complete.position else null,complete.offset)
                historyComplete=true
            }else{
                val opened=newest?:openNewestMonth()
                if(opened!=null){
                    // Use the summary already shown in the chat list. Deletion,
                    // index and avatar revalidation can follow the first screen.
                    val all=withContext(Dispatchers.Default){ChatArchives.messages(opened.data,opened.month)}
                    val rows=withContext(Dispatchers.Default){visible(all,cachedCutoff)}
                    position=publishRows(rows)
                    loadedMonthNames=listOf(opened.month);monthVersions=mapOf(opened.month to opened.version)
                    monthPages[opened.month]=all
                }else{loadedMonthNames=emptyList();monthVersions=emptyMap()}
                historyComplete=true
            }
            rememberMessages(position.first,position.second)
        }catch(e:CancellationException){throw e}
        catch(e:Exception){failure=chatFailure(e)}
        finally{loading=false;initialized=true}
    }
    /** Load the months between the oldest one shown and the result's, then scroll to it. */
    suspend fun show(hit: ChatSearchHit) {
        if (!historyComplete || loadedMonthNames.isEmpty() || (hit.month !in loadedMonthNames && hit.month > (loadedMonthNames.minOrNull() ?: ""))) refreshChat()
        while (true) {
            val oldest = loadedMonthNames.minOrNull() ?: break
            if (hit.month >= oldest || earlierMonth() == null) break
            val count = loadedMonthNames.size
            loadMonth()
            if (loadedMonthNames.size == count) return
        }
        val target = hit.message
        val index = messages.indexOfFirst { it.time == target.time && it.fromMe == target.fromMe && it.sender == target.sender && it.type == target.type && it.text == target.text }
        // List item 0 is the header, so this leaves the message before the result above it.
        if (index >= 0) { positionedInitial = true; list.scrollToItem(index) }
    }
    val pullNewer=rememberUpdatedState<()->Unit>({
        if(!loadingNewerByPull && !loadingHistoryByPull)scope.launch {
            loadingNewerByPull=true
            try{refreshChat();if(!list.canScrollForward)scrollToBottom()}finally{loadingNewerByPull=false}
        }
    })
    val pullThreshold=with(LocalDensity.current){60.dp.toPx()}
    val bottomPull=remember(list,pullThreshold){object:NestedScrollConnection {
        var distance=0f
        override fun onPreScroll(available:Offset,source:NestedScrollSource):Offset {
            if(source==NestedScrollSource.UserInput && available.y>0)distance=0f
            return Offset.Zero
        }
        override fun onPostScroll(consumed:Offset,available:Offset,source:NestedScrollSource):Offset {
            if(source==NestedScrollSource.UserInput && !list.canScrollForward && available.y<0)distance-=available.y
            return Offset.Zero
        }
        override suspend fun onPreFling(available:Velocity):Velocity {
            if(distance>=pullThreshold)pullNewer.value()
            distance=0f
            return Velocity.Zero
        }
    }}
    LaunchedEffect(pageID,initialized) {
        if(!initialized)return@LaunchedEffect
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED){
            while(true){
                refreshChat()
                kotlinx.coroutines.delay(30_000)
            }
        }
    }
    // Beside the loop above, so a slow avatar file never delays its checks.
    LaunchedEffect(pageID,avatarIndex) { refreshAvatars() }
    DisposableEffect(lifecycleOwner,pageID) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) rememberMessages()
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    if(searching){ChatSearchScreen(model,avatarSource,key,{searching=false}){hit->searching=false;scope.launch{show(hit)}};return}
    if(attachments){ChatAttachmentsScreen(model,listOf(chat.archive),mapOf(chat.archive.path to key),chat.id){attachments=false};return}
    Column(Modifier.fillMaxSize().background(canvas)) {
        PageBar(chat.name, back, container = canvas, actions = {
            Box {
                IconButton(onClick = { menu = true }) { Icon(Icons.Outlined.MoreHoriz, L("More actions for {0}", chat.name)) }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text={Text(L("Search"))},enabled=initialized,onClick={menu=false;searching=true})
                    DropdownMenuItem(text={Text(L("Refresh"))},enabled=!loading,onClick={menu=false;scope.launch{refreshChat()}})
                    DropdownMenuItem(text={Text(L("Attachments"))},onClick={menu=false;attachments=true},
                        leadingIcon={Icon(Icons.Outlined.AttachFile,null)})
                }
            }
        })
        failure?.let { Note(it, error = true) }
        PullToRefreshBox(isRefreshing=loadingHistoryByPull,onRefresh={
            if(!loadingHistoryByPull)scope.launch{
                loadingHistoryByPull=true
                try{loadMonth()}finally{loadingHistoryByPull=false}
            }
        },modifier=Modifier.weight(1f).fillMaxWidth().nestedScroll(bottomPull)){
            LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(12.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)) {
                item(key="history") {
                    if (loading && !loadingNewerByPull && !loadingHistoryByPull) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                    } else if ((earlierMonth()!=null)) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        TextButton(onClick = { scope.launch { loadMonth() } }, enabled = !loading) { Text(L("Load earlier messages")) }
                    }
                }
                itemsIndexed(messages,key={index,message->message.id.ifEmpty{"legacy:$index"}}) { index, message ->
                    if (message.time != null && ChatDates.needsTimestamp(message.time, messages.getOrNull(index - 1)?.time)) {
                        Text(ChatDates.separator(message.time), Modifier.fillMaxWidth().padding(vertical = 8.dp),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                    ChatBubble(message, avatarSource,model,key)
                }
            }
            if (messages.isNotEmpty()) {
                Column(
                    Modifier.align(Alignment.CenterEnd).padding(end = 6.dp)
                ) {
                    val colors = IconButtonDefaults.iconButtonColors(
                        contentColor = MaterialTheme.colorScheme.primary.copy(alpha = 0.8f)
                    )
                    val arrow = Modifier.size(30.dp)
                        .background(MaterialTheme.colorScheme.surface.copy(alpha = 0.6f), CircleShape)
                        .padding(7.dp)
                    if (list.canScrollBackward) {
                        IconButton(
                            onClick = { scope.launch { list.scrollToItem(0) } },
                            modifier = Modifier.size(48.dp), colors = colors
                        ) { Icon(Icons.Outlined.ArrowUpward, L("Scroll to top"), arrow) }
                    }
                    if (list.canScrollForward) {
                        IconButton(
                            onClick = { scope.launch { scrollToBottom() } },
                            modifier = Modifier.size(48.dp), colors = colors
                        ) { Icon(Icons.Outlined.ArrowDownward, L("Scroll to bottom"), arrow) }
                    }
                }
            }
            if(loadingNewerByPull)CircularProgressIndicator(Modifier.align(Alignment.BottomCenter).padding(12.dp).size(24.dp),strokeWidth=2.dp)
        }
    }
}

private data class ChatSearchHit(val message: ChatMessage, val month: String)

/** Searches one conversation. Its months are read newest first, once, when the
 *  first term is typed; later terms filter what has been read. */
@Composable private fun ChatSearchScreen(model: AppModel, chat: ChatSummary, key: ByteArray, back: () -> Unit, open: (ChatSearchHit) -> Unit) {
    BackHandler(onBack = back)
    var query by remember { mutableStateOf("") }
    var searched by remember { mutableStateOf(emptyList<ChatSearchHit>()) }
    var checked by remember { mutableIntStateOf(0) }
    var started by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val focus = remember { FocusRequester() }
    val term = query.trim()
    LaunchedEffect(term) { if (term.isNotEmpty()) started = true }
    LaunchedEffect(Unit) { focus.requestFocus() }
    LaunchedEffect(started) {
        if (!started) return@LaunchedEffect
        try {
            val client = model.client("backups")
            for (month in chat.months) {
                val name = ChatArchives.monthName(chat, month)
                val item = client.backupObject(chat.archive.path + "/" + name + ".enc") ?: error(L("This file is not in the backup yet."))
                val data = ChatArchives.open(client, item, name, key)
                val cutoff=ChatDeletions.cached(client.identity,model.context,chat.archive.path)[chat.id]?:0L
                val previous=searched
                val updated=withContext(Dispatchers.Default){
                    previous+ChatArchives.messages(data,month).asReversed()
                        .filter{cutoff==0L || (it.time?.toEpochSecond()?:0)>cutoff}
                        .map{ChatSearchHit(it,month)}
                }
                currentCoroutineContext().ensureActive()
                searched = updated
                checked++
            }
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { failure = e.message ?: e.toString() }
    }
    val finished = checked >= chat.months.size || failure != null
    val hits = remember(term, searched) {
        if (term.isEmpty()) emptyList() else searched.filter { it.message.bubbleText(chat.isRoom).contains(term, ignoreCase = true) }
    }
    Column(Modifier.fillMaxSize()) {
        PageBar(chat.name, back)
        OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp).focusRequester(focus),
            placeholder = { Text(L("Search this chat")) }, leadingIcon = { Icon(Icons.Outlined.Search, null) }, singleLine = true)
        failure?.let { Note(it, error = true) }
        if (started && !finished) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            Text(L("Searching messages · {0} of {1} months checked", checked, chat.months.size),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (term.isNotEmpty() && hits.isEmpty() && finished && failure == null)
            EmptyState(L("No results"), L("No messages match “{0}”.", term), Icons.Outlined.Search)
        else LazyColumn(Modifier.weight(1f)) {
            items(hits) { hit ->
                val sender = if (hit.message.fromMe) L("Me") else hit.message.sender.ifEmpty { chat.name }
                ListItem(overlineContent = { Text(sender + (hit.message.time?.let { " · " + ChatDates.short(it) } ?: ""), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    headlineContent = { Text(hit.message.bubbleText(chat.isRoom), maxLines = 3, overflow = TextOverflow.Ellipsis) },
                    modifier = Modifier.clickable { open(hit) })
            }
        }
    }
}

/** A WeChat note in its bubble, drawn like WeChat's own card (iOS: ChatNoteCard): the first
 * line as the title, the next two as a summary, up to four of its pictures and videos, and
 * "Note". A tap opens the whole note (ChatNoteDialog). */
@Composable private fun ChatNoteCard(items:List<ChatNoteItem>,textColor:Color,textStyle:androidx.compose.ui.text.TextStyle,
                                      model:AppModel,archive:ChatArchive,key:ByteArray,open:()->Unit) {
    val secondary=MaterialTheme.colorScheme.onSurfaceVariant
    val lines=remember(items){items.flatMap{it.text.lines()}.map{it.trim()}.filter{it.isNotEmpty()}}
    val media=remember(items){items.filter{it.kind=="image"||it.kind=="video"}.take(4)}
    Column(Modifier.width(226.dp).clickable(onClick=open),verticalArrangement=Arrangement.spacedBy(6.dp)) {
        lines.firstOrNull()?.let{Text(it,color=textColor,style=textStyle,maxLines=1,overflow=TextOverflow.Ellipsis)}
        if(lines.size>1)Text(lines.drop(1).joinToString("\n"),style=MaterialTheme.typography.bodyMedium,color=secondary,
            maxLines=2,overflow=TextOverflow.Ellipsis)
        if(media.isNotEmpty())Row(horizontalArrangement=Arrangement.spacedBy(4.dp)){
            for(item in media){
                val tile=Modifier.size(53.dp)
                val attachment=item.attachment
                if(attachment!=null)ChatGalleryPreview(model,ChatGalleryItem(attachment,archive),key,tile)
                else Box(tile.clip(RoundedCornerShape(8.dp)).background(MaterialTheme.colorScheme.surfaceVariant))
            }
        }
        Text(L("Note"),style=MaterialTheme.typography.bodySmall,color=secondary)
    }
}

/** The whole note, opened from its card (iOS: ChatNoteSheet). Its pictures open in the viewer above it. */
@Composable private fun ChatNoteDialog(items:List<ChatNoteItem>,model:AppModel,archive:ChatArchive,key:ByteArray,dismiss:()->Unit) {
    Dialog(onDismissRequest=dismiss,properties=DialogProperties(usePlatformDefaultWidth=false)){
        Surface(Modifier.fillMaxSize()){
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()){
                PageBar(L("Note"),dismiss)
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp)){
                    ChatNoteContent(items,MaterialTheme.colorScheme.onSurface,
                        MaterialTheme.typography.bodyLarge.copy(fontSize=17.sp,lineHeight=24.sp),model,archive,key)
                }
            }
        }
    }
}

/** A WeChat note's blocks in order (iOS: ChatNoteContent). Pictures, videos and files open
 * like any chat attachment; media the computer never saved (WeChat downloads a note's media
 * only when the note is opened) is named instead. */
@Composable private fun ChatNoteContent(items:List<ChatNoteItem>,textColor:Color,textStyle:androidx.compose.ui.text.TextStyle,
                                         model:AppModel,archive:ChatArchive,key:ByteArray) {
    val secondary=MaterialTheme.colorScheme.onSurfaceVariant
    Column(verticalArrangement=Arrangement.spacedBy(8.dp)) {
        for(item in items){
            val attachment=item.attachment
            when {
                attachment!=null -> ChatAttachmentBubble(model,attachment,archive,key)
                item.text.isNotEmpty() -> SelectionContainer{Text(linkedText(item.text),color=textColor,style=textStyle)}
                item.kind!="text" -> Column {
                    Text(when(item.kind){"image"->L("[Photo]");"video"->L("[Video]");else->item.name.ifEmpty{L("[File]")}},color=textColor,style=textStyle)
                    Text(L("Not saved on the computer"),style=MaterialTheme.typography.bodySmall,color=secondary)
                }
            }
        }
    }
}

@Composable private fun ChatBubble(message: ChatMessage, chat: ChatSummary,model:AppModel,key:ByteArray) {
    if (message.type == 10000) {
        Text(message.text, Modifier.fillMaxWidth().padding(horizontal = 40.dp), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        return
    }
    val dark = isSystemInDarkTheme()
    val fill = if (message.fromMe) { if (dark) Color(0xFF3DB059) else Color(0xFF95EC69) }
        else if (dark) Color(0xFF2B2B2B) else Color.White
    val tail = remember(message.fromMe) { GenericShape { size, _ ->
        val edge = if (message.fromMe) 0f else size.width
        moveTo(edge, 0f); lineTo(if (message.fromMe) size.width else 0f, size.height / 2); lineTo(edge, size.height); close()
    } }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val bubbleWidth = minOf(560.dp, (maxWidth - 88.dp).coerceAtLeast(100.dp))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = if (message.fromMe) Arrangement.End else Arrangement.Start,
            verticalAlignment = Alignment.Top) {
            if (!message.fromMe) { ChatAvatar(chat.avatarFor(message), message.sender.ifEmpty { chat.name }, false); Spacer(Modifier.width(10.dp)) }
            Column(Modifier.widthIn(max = bubbleWidth), horizontalAlignment = if (message.fromMe) Alignment.End else Alignment.Start,
                verticalArrangement = Arrangement.spacedBy(5.dp)) {
                if (chat.isRoom && !message.fromMe && message.sender.isNotEmpty()) {
                    Text(message.sender, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                val textColor=if(message.fromMe)Color.Black else MaterialTheme.colorScheme.onSurface
                val textStyle=MaterialTheme.typography.bodyLarge.copy(fontSize=17.sp,lineHeight=24.sp)
                var noteOpen by remember(message.id){mutableStateOf(false)}
                if(message.attachment!=null && message.items==null){
                    ChatAttachmentBubble(model,message.attachment,chat.archive,key)
                } else Box {
                    Column(Modifier.background(fill,RoundedCornerShape(5.dp)).padding(horizontal=12.dp,vertical=10.dp)) {
                        val items=message.items
                        if(items!=null){
                            ChatNoteCard(items,textColor,textStyle,model,chat.archive,key){noteOpen=true}
                            if(noteOpen)ChatNoteDialog(items,model,chat.archive,key){noteOpen=false}
                        } else {
                            SelectionContainer {Text(linkedText(message.bubbleText(chat.isRoom)),color=textColor,style=textStyle)}
                            if(message.type in listOf(3,34,43,47)){Text(L("Attachment unavailable for this message"),style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)}
                        }
                    }
                    Box(Modifier.align(if (message.fromMe) Alignment.TopEnd else Alignment.TopStart)
                        .offset(x = if (message.fromMe) 6.dp else (-6).dp, y = 14.dp).size(6.dp, 12.dp).background(fill, tail))
                }
            }
            if (message.fromMe) { Spacer(Modifier.width(10.dp)); ChatAvatar(chat.avatarFor(message), "", true) }
        }
    }
}

@Composable private fun ChatAvatar(data: ByteArray?, name: String, fromMe: Boolean) {
    val cached=remember(data){data?.let(ChatAvatarImages::cached)}
    val image by produceState<Bitmap?>(cached, data) {
        value = withContext(Dispatchers.Default) { data?.let(ChatAvatarImages::image) }
    }
    Box(Modifier.size(40.dp).clip(RoundedCornerShape(4.dp)).background(MaterialTheme.colorScheme.surfaceContainerHighest),
        contentAlignment = Alignment.Center) {
        if (image != null) Image(image!!.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else if (fromMe || name.isEmpty()) Icon(Icons.Outlined.Person, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        else Text(name.take(1), style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}


@Composable private fun ChatAttachmentsScreen(model:AppModel,archives:List<ChatArchive>,keys:Map<String,ByteArray>,conversation:String?,back:()->Unit){
    BackHandler(onBack=back)
    val pageScope="${model.identity?.scope}:${model.contentGeneration}"
    val pageName="gallery:"+archives.map{it.path+":"+(keys[it.path]?.let{key->hex(sha(key))}?:"locked")}.sorted().joinToString("|")
    val cacheEpoch=ChatPageCache.epoch
    val pageID="$pageScope:$pageName:$cacheEpoch"
    val initial=remember(pageID){ChatPageCache.peek<CachedChatGallery>(pageScope,pageName)}
    var cachedGallery by remember(pageID){mutableStateOf(initial)}
    var restored by remember(pageID){mutableStateOf(initial!=null)}
    var items by remember(pageID){mutableStateOf(initial?.items.orEmpty())}
    var loading by remember(pageID){mutableStateOf(initial==null)}
    var failure by remember{mutableStateOf<String?>(null)}
    var query by remember{mutableStateOf("")}
    var selected by remember{mutableStateOf<ChatGalleryItem?>(null)}
    var gridView by remember(pageID, conversation) { mutableStateOf(true) }
    LaunchedEffect(pageID,archives.map{it.path+it.index.cid}){
        if(!restored){
            val saved=ChatPageCache.load(model.context,pageScope,pageName,ChatPageCache.gallery)
            if(saved!=null){cachedGallery=saved;items=saved.items;loading=false}
            currentCoroutineContext().ensureActive();restored=true
        }
        loading=true;failure=null
        try {
            val found=mutableListOf<CachedGalleryAccount>()
            for(archive in archives){
                val key=keys[archive.path]?:continue
                try {
                    val client=model.client("backups")
                    val objectFile=client.backupObject(archive.path+"/attachments.json.enc")
                    if(objectFile==null){
                        cachedGallery?.accounts?.firstOrNull{it.archive.path==archive.path}?.let{found+=it}
                        continue
                    }
                    ChatDeletions.read(client,model.context,archive.path)
                    val bytes=ChatArchives.open(client,objectFile,"attachments.json",key)
                    found+=withContext(Dispatchers.Default){
                        val catalog=org.json.JSONObject(bytes.toString(Charsets.UTF_8))
                        check(catalog.optInt("version")==1){L("Unsupported backup format")}
                        CachedGalleryAccount(archive,catalog.rows("attachments").map(ChatAttachment::from).filter{it.kind!="preview"})
                    }
                }catch(e:CancellationException){throw e}
                catch(e:Exception){
                    failure=chatFailure(e)
                    cachedGallery?.accounts?.firstOrNull{it.archive.path==archive.path}?.let{found+=it}
                }
            }
            val snapshot=withContext(Dispatchers.Default){CachedChatGallery(found)}
            currentCoroutineContext().ensureActive()
            if(pageScope!="${model.identity?.scope}:${model.contentGeneration}"||cacheEpoch!=ChatPageCache.epoch)return@LaunchedEffect
            cachedGallery=snapshot;items=snapshot.items
            ChatPageCache.save(model.context,pageScope,pageName,snapshot,ChatPageCache.gallery,cacheEpoch)
        }finally{loading=false}
    }

    val visible=items.filter{item->
        (model.identity?.let{ChatDeletions.allows(it,model.context,item.archive.path,item.attachment,conversation)}?:false)&&
        (conversation==null || item.attachment.conversationId==conversation || conversation in item.attachment.conversations)
    }
    val shown=ChatGalleryItem.preferringOriginals(visible).filter{item->
        query.isBlank()||item.attachment.userName.contains(query,true)
    }
    Column(Modifier.fillMaxSize()){
        PageBar(L("Attachments"), back, actions = {
            IconButton(onClick = { gridView = !gridView }) {
                Icon(if (gridView) Icons.AutoMirrored.Outlined.List else Icons.Outlined.GridView,
                    if (gridView) L("List view") else L("Grid view"))
            }
        })
        OutlinedTextField(query,{query=it},Modifier.fillMaxWidth().padding(12.dp),singleLine=true,placeholder={Text(L("Search"))})
        failure?.let{Note(it,error=true)}
        if(loading && items.isEmpty())Box(Modifier.fillMaxWidth().padding(32.dp),contentAlignment=Alignment.Center){CircularProgressIndicator()}
        else if(shown.isEmpty()&&!NodeConnection.offline)EmptyState(L("No attachments in this backup yet"),"",Icons.Outlined.AttachFile)
        else if (gridView) LazyVerticalGrid(
            columns = GridCells.Adaptive(104.dp), modifier = Modifier.weight(1f),
            contentPadding = PaddingValues(16.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            items(shown, key = { it.id }) { item ->
                Column(Modifier.fillMaxWidth().clickable { selected = item }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    ChatGalleryPreview(model, item, keys[item.archive.path], Modifier.fillMaxWidth().aspectRatio(1f))
                    Text(item.attachment.userName, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                    Text(attachmentDetails(model.context, item.attachment), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        else LazyColumn(Modifier.weight(1f)){
            items(shown,key={it.id}){item->
                ListItem(headlineContent={Text(item.attachment.userName,maxLines=2,overflow=TextOverflow.Ellipsis)},
                    supportingContent={Text(attachmentDetails(model.context,item.attachment))},
                    leadingContent={ChatGalleryPreview(model,item,keys[item.archive.path],Modifier.size(48.dp))},
                    modifier=Modifier.clickable{selected=item})
            }
        }
    }
    selected?.let{item->keys[item.archive.path]?.let{key->ChatAttachmentViewer(model,item.attachment,item.archive,key){selected=null}}}
}

@Composable private fun ChatGalleryPreview(model: AppModel, item: ChatGalleryItem, key: ByteArray?, modifier: Modifier) {
    val attachment = item.attachment
    val preview = if (item.archive.isWeChat) attachment.weChatThumbnail else attachment.preview
    val identity = model.identity
    var image by remember(identity?.scope, item.id, attachment.sha256, preview?.sha256) { mutableStateOf<Bitmap?>(null) }
    var loading by remember(identity?.scope, item.id) { mutableStateOf(false) }
    LaunchedEffect(identity?.scope, item.id, attachment.sha256, preview?.sha256) {
        if (identity == null || key == null) return@LaunchedEffect
        val original = attachment.userFile?.takeIf { it.isImage }
        if (original == null && preview?.isImage != true) return@LaunchedEffect
        loading = true
        try {
            val cached = original?.let { ChatAttachmentFiles.cachedFile(model.context, identity, it, item.archive, key) }
            val file = cached ?: preview?.takeIf { it.isImage }?.let {
                ChatAttachmentFiles.file(model.context, identity, it, item.archive, key)
            }
            val decoded = file?.let { withContext(Dispatchers.Default) { chatAttachmentBitmap(it, 540) } }
            currentCoroutineContext().ensureActive()
            if (model.identity?.scope == identity.scope) image = decoded
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { image = null }
        finally { loading = false }
    }
    Box(modifier.clip(RoundedCornerShape(8.dp)).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
        val bitmap = image
        when {
            bitmap != null -> Image(bitmap.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            loading -> CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
            else -> Icon(when (attachment.kind) {
                "image" -> Icons.Outlined.Photo
                "video" -> Icons.Outlined.VideoFile
                "audio" -> Icons.Outlined.GraphicEq
                else -> Icons.Outlined.Description
            }, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (attachment.kind == "video" && bitmap != null) {
            Icon(Icons.Outlined.PlayCircle, null, Modifier.size(28.dp), tint = Color.White)
        }
    }
}

private fun attachmentDetails(context:android.content.Context,attachment:ChatAttachment):String {
    val file=attachment.userFile?:return L("Attachment unavailable for this message")
    return file.fileExtension.uppercase()+" · "+android.text.format.Formatter.formatShortFileSize(context,file.size)
}

private val chatLinkStyles=TextLinkStyles(SpanStyle(color=Color(0xFF576B95)))

/** Bubble text whose http(s) links open in the browser through LocalUriHandler. Long links
 * show their start and "…"; the tap opens the whole link. */
private fun linkedText(text:String):AnnotatedString = buildAnnotatedString {
    var cursor=0
    for(range in ChatLinks.ranges(text)){
        append(text.substring(cursor,range.first))
        val link=text.substring(range)
        withLink(LinkAnnotation.Url(link,chatLinkStyles)){append(ChatLinks.shortened(link))}
        cursor=range.last+1
    }
    append(text.substring(cursor))
}

private fun chatAttachmentBitmap(file:File,pixels:Int):Bitmap? {
    val bounds=BitmapFactory.Options().apply{inJustDecodeBounds=true};BitmapFactory.decodeFile(file.path,bounds)
    if(bounds.outWidth<=0 || bounds.outHeight<=0)return null
    var sample=1;while(maxOf(bounds.outWidth,bounds.outHeight)/sample>pixels)sample*=2
    return BitmapFactory.decodeFile(file.path,BitmapFactory.Options().apply{inSampleSize=sample})
}

@Composable private fun ChatAttachmentBubble(model:AppModel,attachment:ChatAttachment,archive:ChatArchive,key:ByteArray){
    val shown = if (archive.isWeChat) attachment.weChatThumbnail else attachment.preview ?: attachment
    var image by remember(attachment.id, shown?.sha256){mutableStateOf<Bitmap?>(null)}
    var loading by remember{mutableStateOf(false)}
    var failure by remember{mutableStateOf(false)}
    var open by remember{mutableStateOf(false)}
    LaunchedEffect(attachment.sha256, shown?.sha256, open){
        val identity=model.identity
        if(shown?.isImage == true && identity!=null){
            loading=true
            try{
                // The original replaces the compressed preview as soon as it is local;
                // the viewer that just closed (open) is what usually makes it local.
                val original=attachment.userFile
                val cached=if(original!=null&&original.isImage)ChatAttachmentFiles.cachedFile(model.context,identity,original,archive,key)else null
                val decoded=if(cached!=null)withContext(Dispatchers.Default){chatAttachmentBitmap(cached,1024)}
                else{
                    val file=ChatAttachmentFiles.file(model.context,identity,shown,archive,key)
                    withContext(Dispatchers.Default){
                        if (archive.isWeChat) BitmapFactory.decodeFile(file.path) else chatAttachmentBitmap(file, 1024)
                    }
                }
                if(model.identity?.scope==identity.scope)image=decoded
            }catch(e:CancellationException){throw e}catch(_:Exception){failure=true}finally{loading=false}
        }
    }
    // Photos take a fixed box before they decode: the catalog has no
    // dimensions, and a bubble that grew on load pushed the rows around.
    // A video with WeChat's cover takes the same box, with a play badge.
    if((attachment.preview?:attachment).isImage || shown?.isImage == true)Box(Modifier.size(180.dp).clip(RoundedCornerShape(3.dp)).background(MaterialTheme.colorScheme.surfaceVariant).clickable{open=true},contentAlignment=Alignment.Center){
        when{
            image!=null->Image(image!!.asImageBitmap(),attachment.userName,Modifier.fillMaxSize(),contentScale=ContentScale.Crop)
            loading->CircularProgressIndicator(Modifier.size(24.dp),strokeWidth=2.dp)
            else->Icon(if(failure)Icons.Outlined.Refresh else if(attachment.kind=="video")Icons.Outlined.PlayCircle else Icons.Outlined.Photo,attachment.userName,tint=MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if(attachment.kind=="video" && image!=null)Box(Modifier.size(48.dp).background(Color.Black.copy(alpha=0.35f),CircleShape),contentAlignment=Alignment.Center){
            Icon(Icons.Outlined.PlayArrow,null,Modifier.size(32.dp),tint=Color.White)
        }
    }
    else Box(Modifier.widthIn(max=220.dp).clickable{open=true}){
        Row(horizontalArrangement=Arrangement.spacedBy(10.dp),verticalAlignment=Alignment.CenterVertically){
            if(loading)CircularProgressIndicator(Modifier.size(24.dp),strokeWidth=2.dp)
            else Icon(when(attachment.kind){"image"->Icons.Outlined.Photo;"video"->Icons.Outlined.PlayCircle;"audio"->Icons.Outlined.GraphicEq;else->Icons.Outlined.Description},null)
            Column{
                Text(attachment.userName,maxLines=2,overflow=TextOverflow.Ellipsis)
                Text(if(failure)L("Retry") else attachmentDetails(model.context,attachment),style=MaterialTheme.typography.bodySmall,color=MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    if(open)ChatAttachmentViewer(model,attachment,archive,key){open=false}
}

@Composable private fun ChatAttachmentViewer(model:AppModel,attachment:ChatAttachment,archive:ChatArchive,key:ByteArray,dismiss:()->Unit){
    val context=LocalContext.current
    var file by remember{mutableStateOf<File?>(null)}
    var bitmap by remember{mutableStateOf<Bitmap?>(null)}
    var failure by remember{mutableStateOf<String?>(null)}
    var retry by remember{mutableIntStateOf(0)}
    var reloadedAfterReset by remember{mutableStateOf(false)}
    var received by remember{mutableLongStateOf(0)}
    var cover by remember{mutableStateOf<Bitmap?>(null)}
    val shown=attachment.userFile?:attachment
    val scope=rememberCoroutineScope()
    fun external(share:Boolean){
        val source=file?:return
        scope.launch{
            try{
                val exported=withContext(Dispatchers.IO){
                    File(context.cacheDir,"exports/chat-${hex(sha((model.identity?.scope.orEmpty()+attachment.sha256).toByteArray()))}/${source.name}").also{target->
                        target.parentFile?.mkdirs();source.copyTo(target,overwrite=true)
                    }
                }
                val uri=FileProvider.getUriForFile(context,context.packageName+".exports",exported)
                val intent=if(share)Intent(Intent.ACTION_SEND).apply{type=shown.contentMime;putExtra(Intent.EXTRA_STREAM,uri)}
                    else Intent(Intent.ACTION_VIEW).apply{setDataAndType(uri,if(shown.kind=="video")"video/*" else shown.contentMime)}
                intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                intent.clipData=ClipData.newRawUri(source.name,uri)
                context.startActivity(if(share)Intent.createChooser(intent,L("Share")) else intent)
            }catch(_:Exception){failure=L("No app can open this file. Save or share it instead.")}
        }
    }
    LaunchedEffect(shown.id,shown.sha256,shown.fileName,retry){
        file=null;bitmap=null;failure=null;received=0
        val identity=model.identity?:return@LaunchedEffect
        if(attachment.userFile==null){failure=L("Attachment unavailable for this message");return@LaunchedEffect}
        try{
            val restored=ChatAttachmentFiles.file(context,identity,shown,archive,key){done,_->scope.launch{received=done}}
            val image=if(shown.isImage)withContext(Dispatchers.Default){chatAttachmentBitmap(restored,4096)}else null
            if(model.identity?.scope==identity.scope){file=restored;bitmap=image}
        }catch(e:CancellationException){
            // Not this viewer closing but the app's own state moving under the load (the cache
            // was cleared, the connection was reset): nothing for the person to act on, so load
            // again once. A second one means the drive itself changed and the screen will reload.
            if(kotlinx.coroutines.currentCoroutineContext()[kotlinx.coroutines.Job]?.isActive != false){
                if(reloadedAfterReset)failure=L("Attachment unavailable for this message") else {reloadedAfterReset=true;retry++}
            }
            throw e
        }catch(e:Exception){failure=e.message}
    }
    LaunchedEffect(attachment.sha256,shown.sha256){
        cover=null
        val identity=model.identity
        val thumb=if(archive.isWeChat)attachment.weChatThumbnail else attachment.preview
        if(shown.kind=="image"&&thumb!=null&&thumb.isImage&&identity!=null){
            try{
                val thumbFile=ChatAttachmentFiles.file(context,identity,thumb,archive,key)
                val decoded=withContext(Dispatchers.Default){if(archive.isWeChat)BitmapFactory.decodeFile(thumbFile.path)else chatAttachmentBitmap(thumbFile,1024)}
                if(model.identity?.scope==identity.scope)cover=decoded
            }catch(e:CancellationException){throw e}catch(_:Exception){}
        }
    }
    Dialog(onDismissRequest=dismiss,properties=DialogProperties(usePlatformDefaultWidth=false)){
        Surface(Modifier.fillMaxSize().dragDownToClose(dismiss)){
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()){
                PageBar(attachment.userName,dismiss,actions={
                    if(file!=null){IconButton(onClick={external(true)}){Icon(Icons.Outlined.Share,L("Share"))}}
                })
                when{
                    failure!=null->Column(Modifier.padding(24.dp)){Text(failure!!);TextButton(onClick={retry++}){Text(L("Retry"))}}
                    file == null && shown.kind == "video" ->
                        Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                            VideoLoadingSpinner(MaterialTheme.colorScheme.primary)
                        }
                    file==null&&shown.kind=="image"->Box(Modifier.weight(1f).fillMaxWidth()){
                        if(cover!=null)Image(cover!!.asImageBitmap(),attachment.userName,Modifier.fillMaxSize(),contentScale=ContentScale.Fit)
                        LinearProgressIndicator(progress={if(shown.size==0L)0f else (received.toDouble()/shown.size).toFloat()},modifier=Modifier.align(Alignment.BottomCenter).fillMaxWidth())
                    }
                    file==null->Column(Modifier.weight(1f).fillMaxWidth().padding(32.dp),verticalArrangement=Arrangement.Center,horizontalAlignment=Alignment.CenterHorizontally){
                        LinearProgressIndicator(progress={if(shown.size==0L)0f else (received.toDouble()/shown.size).toFloat()})
                        Text(L("Downloading…"))
                        Text(android.text.format.Formatter.formatShortFileSize(context,received)+" / "+android.text.format.Formatter.formatShortFileSize(context,shown.size))
                    }
                    bitmap!=null->Box(Modifier.weight(1f).fillMaxWidth()){ZoomableImage(attachment.userName,bitmap!!,me.saket.telephoto.zoomable.rememberZoomableState(),{})}
                    // Containers Android's player cannot open play through libVLC.
                    shown.kind=="video"&&playsWithVlc(shown.fileName)->{
                        val local=file!!
                        Box(Modifier.weight(1f).fillMaxWidth()){
                            MediaPlayback(shown.displayName,video=true,onLongClick=null){context,preparing->
                                VlcVideoPlayer(context,local,cover,failure={message->failure=message},onLoaded={},onPreparing=preparing)
                            }
                        }
                    }
                    shown.kind=="video"->{
                        var waiting by remember { mutableStateOf(true) }
                        Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                            AndroidView(
                                factory = { context ->
                                    VideoView(context).apply {
                                        setMediaController(MediaController(context).also { it.setAnchorView(this) })
                                        setOnPreparedListener {
                                            waiting = false
                                            start()
                                        }
                                        setOnInfoListener { _, event, _ ->
                                            when (event) {
                                                MediaPlayer.MEDIA_INFO_BUFFERING_START -> waiting = true
                                                MediaPlayer.MEDIA_INFO_BUFFERING_END -> waiting = false
                                            }
                                            false
                                        }
                                        setOnErrorListener { _, _, _ ->
                                            failure = L("This media could not be played.")
                                            true
                                        }
                                        setVideoURI(Uri.fromFile(file))
                                    }
                                },
                                modifier = Modifier.fillMaxSize(),
                                onRelease = { it.stopPlayback() }
                            )
                            if (waiting) VideoLoadingSpinner(MaterialTheme.colorScheme.primary)
                        }
                    }
                    else->Column(Modifier.padding(24.dp),verticalArrangement=Arrangement.spacedBy(16.dp)){
                        Icon(Icons.Outlined.Description,null,Modifier.size(48.dp));Text(shown.displayName)
                        Text(shown.fileExtension.uppercase()+" · "+android.text.format.Formatter.formatShortFileSize(context,attachment.size))
                        Button(onClick={external(false)}){Text(L("Open"))}
                        OutlinedButton(onClick={external(true)}){Text(L("Share"))}
                    }
                }
            }
        }
    }
}

private object ChatDates {
    /** Today: the time; this year: day and month; otherwise the full date. */
    fun short(time: OffsetDateTime): String {
        val local = time.atZoneSameInstant(ZoneId.systemDefault())
        val today = LocalDate.now()
        return when {
            local.toLocalDate() == today -> local.toLocalTime().format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT))
            local.year == today.year -> local.format(DateTimeFormatter.ofPattern("MMM d"))
            else -> local.toLocalDate().format(DateTimeFormatter.ofLocalizedDate(FormatStyle.SHORT))
        }
    }

    fun needsTimestamp(time: OffsetDateTime, previous: OffsetDateTime?): Boolean = previous == null ||
        time.atZoneSameInstant(ZoneId.systemDefault()).toLocalDate() != previous.atZoneSameInstant(ZoneId.systemDefault()).toLocalDate() ||
        Duration.between(previous, time).abs().seconds >= 300

    fun separator(time: OffsetDateTime): String {
        val local = time.atZoneSameInstant(ZoneId.systemDefault())
        return if (local.toLocalDate() == LocalDate.now()) local.format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT))
            else local.format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT))
    }
}

/** A lost connection with the node now Offline is shown by the Offline row, which clears itself
 *  on recovery; an error here could not be acted on. */
private suspend fun chatFailure(e: Exception): String? =
    if (NodeConnection.offlineExplains(e)) null else e.message ?: e.toString()
