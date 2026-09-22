package uk.inoku.lifedrive.core

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext

/** Marks automatic backup work, including its nested signed requests. */
class BackgroundBackup : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<BackgroundBackup>
}

/** Backups finish their current request, then yield to viewer reads and preloads. */
object MediaReadPriority {
    private val readers = MutableStateFlow(0)

    suspend fun <T> read(block: suspend () -> T): T {
        synchronized(this) { readers.value++ }
        try { return block() }
        finally { synchronized(this) { readers.value-- } }
    }

    suspend fun awaitBackgroundTurn() {
        if (currentCoroutineContext()[BackgroundBackup] != null) readers.first { it == 0 }
    }
}
