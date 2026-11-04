package uk.inoku.lifedrive.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uk.inoku.lifedrive.core.*
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/** Every backed-up conversation of one chat app, most recent first. */
@Composable fun ChatListScreen(model: AppModel, app: ChatApp, back: () -> Unit) {
    val account = "${model.identity?.scope}:${model.contentGeneration}:${app.folder}"
    val cachedArchives = ChatArchives.archives(app, model.backups)
    var discoveredArchives by remember(account) { mutableStateOf<List<ChatArchive>?>(null) }
    var discovering by remember(account) { mutableStateOf(true) }
    var discoveryFailure by remember(account) { mutableStateOf<String?>(null) }
    val archives = discoveredArchives ?: cachedArchives
    // Reload when an archive is added, removed or replaced.
    val loadKey = archives.joinToString("|") { it.path + ":" + it.index.cid + ":" + it.keyFile.cid }
    var chats by remember(account) { mutableStateOf<List<ChatSummary>>(emptyList()) }
    var keys by remember(account) { mutableStateOf<Map<String, ByteArray>>(emptyMap()) }
    var locked by remember(account) { mutableStateOf<List<Pair<ChatArchive, ChatCrypto.KeyFile>>>(emptyList()) }
    var unlocking by remember(account) { mutableStateOf<Pair<ChatArchive, ChatCrypto.KeyFile>?>(null) }
    var loaded by remember(account) { mutableStateOf(false) }
    var failure by remember(account) { mutableStateOf<String?>(null) }
    var query by remember(account) { mutableStateOf("") }
    var reload by remember(account) { mutableIntStateOf(0) }
    var open by remember(account) { mutableStateOf<ChatSummary?>(null) }
    val store = remember(account) { ChatKeyStore(model.context) }

    val cachedKey = cachedArchives.joinToString("|") { it.path + ":" + it.index.cid }
    LaunchedEffect(account, cachedKey, reload) {
        discovering = true
        try {
            discoveredArchives = model.client("backups").chatArchives(app)
            discoveryFailure = null
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { discoveryFailure = e.message ?: e.toString() }
        finally { discovering = false }
    }

    LaunchedEffect(account, loadKey, reload) {
        failure = null
        if (chats.isEmpty() && locked.isEmpty()) loaded = false
        val found = mutableListOf<ChatSummary>(); val foundKeys = mutableMapOf<String, ByteArray>()
        val foundLocked = mutableListOf<Pair<ChatArchive, ChatCrypto.KeyFile>>()
        val client = runCatching { model.client("backups") }.getOrNull()
        if (client != null) for (archive in archives) {
            try {
                val file = ChatCrypto.keyFile(ChatArchives.read(client, archive.keyFile))
                val key = store.load(file.salt)
                if (key == null) { foundLocked += archive to file; continue }
                val index = ChatCrypto.open(ChatArchives.read(client, archive.index), "index.json", key)
                found += ChatArchives.summaries(index, archive)
                foundKeys[archive.path] = key
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { failure = e.message ?: e.toString() }
        }
        chats = found; keys = foundKeys; locked = foundLocked; loaded = true
    }

    open?.let { chat ->
        val key = keys[chat.archive.path]
        if (key != null) { ChatScreen(model, chat, key) { open = null }; return }
    }
    BackHandler(onBack = back)
    val term = query.trim()
    val shown = chats.sortedByDescending { it.lastTime }.filter {
        term.isEmpty() || it.name.contains(term, ignoreCase = true) || it.lastPreview.contains(term, ignoreCase = true)
    }
    Column {
        PageBar(app.label, back)
        OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            placeholder = { Text(L("Search chats")) }, leadingIcon = { Icon(Icons.Outlined.Search, null) }, singleLine = true)
        failure?.let { Note(it, error = true) }
        discoveryFailure?.let { Note(it, error = true) }
        when {
            (!loaded || discovering) && chats.isEmpty() && locked.isEmpty() -> Box(Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            archives.isEmpty() && discoveryFailure == null -> EmptyState(L("No {0} chats backed up", app.label),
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
                items(shown, key = { it.archive.path + "/" + it.id }) { chat -> ChatRow(chat) { open = chat } }
            }
        }
    }
    unlocking?.let { (archive, file) ->
        ChatPasswordDialog(archive.path.split('/').getOrNull(1).orEmpty(), file, dismiss = { unlocking = null }) { key ->
            store.save(file.salt, key); unlocking = null; reload++
        }
    }
}

@Composable private fun ChatRow(chat: ChatSummary, open: () -> Unit) {
    val avatar by produceState<Bitmap?>(null, chat.avatar) {
        value = withContext(Dispatchers.Default) {
            chat.avatar?.let { bytes ->
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) null else {
                    var sample = 1
                    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 176) sample *= 2
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
                }
            }
        }
    }
    Row(Modifier.fillMaxWidth().clickable(onClick = open).padding(horizontal = 16.dp, vertical = 10.dp),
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

/** One conversation, opened at its newest month; earlier months load on demand. */
@Composable private fun ChatScreen(model: AppModel, chat: ChatSummary, key: ByteArray, back: () -> Unit) {
    BackHandler(onBack = back)
    var messages by remember { mutableStateOf<List<ChatMessage>>(emptyList()) }
    var loadedMonths by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    var failure by remember { mutableStateOf<String?>(null) }
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    suspend fun loadMonth() {
        if (loading || loadedMonths >= chat.months.size) return
        loading = true; failure = null
        try {
            val name = ChatArchives.monthName(chat, chat.months[loadedMonths])
            val client = model.client("backups")
            val item = client.backupObject(chat.archive.path + "/" + name + ".enc")
                ?: error(L("This month of the chat is not in the backup listing. Pull to refresh Synced devices."))
            val data = ChatCrypto.open(ChatArchives.read(client, item), name, key)
            messages = ChatArchives.messages(data) + messages
            loadedMonths++
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { failure = e.message ?: e.toString() }
        finally { loading = false }
    }
    LaunchedEffect(chat) {
        loadMonth()
        if (messages.isNotEmpty()) list.scrollToItem(messages.size)
    }
    Column {
        PageBar(chat.name, back)
        failure?.let { Note(it, error = true) }
        LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)) {
            item {
                if (loadedMonths < chat.months.size) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                    TextButton(onClick = { scope.launch { loadMonth() } }, enabled = !loading) { Text(L("Load earlier messages")) }
                } else if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
            itemsIndexed(messages) { index, message ->
                val day = message.time?.atZoneSameInstant(ZoneId.systemDefault())?.toLocalDate()
                if (index == 0 || day != messages[index - 1].time?.atZoneSameInstant(ZoneId.systemDefault())?.toLocalDate()) {
                    Text(day?.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)).orEmpty(), Modifier.fillMaxWidth().padding(top = 8.dp),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                }
                ChatBubble(message, chat.isRoom)
            }
        }
    }
}

@Composable private fun ChatBubble(message: ChatMessage, showSender: Boolean) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = if (message.fromMe) Arrangement.End else Arrangement.Start) {
        Column(Modifier.fillMaxWidth(0.8f), horizontalAlignment = if (message.fromMe) Alignment.End else Alignment.Start) {
            if (showSender && !message.fromMe && message.sender.isNotEmpty()) {
                Text(message.sender, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (message.type == 10000) {
                Text(message.text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else SelectionContainer {
                Text(message.display, Modifier
                    .background(if (message.fromMe) MaterialTheme.colorScheme.primary.copy(alpha = 0.2f) else MaterialTheme.colorScheme.surfaceVariant,
                        RoundedCornerShape(14.dp))
                    .padding(horizontal = 12.dp, vertical = 8.dp))
            }
            message.time?.let {
                Text(it.atZoneSameInstant(ZoneId.systemDefault()).toLocalTime().format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT)),
                    style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
}
