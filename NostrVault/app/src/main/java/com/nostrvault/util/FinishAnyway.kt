package com.nostrvault.util

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * For work that must not stop halfway because the person left the page: a delete in several places, a
 * publish and its bookkeeping, a wipe. Starts in this scope and runs to its end even when the scope is
 * cancelled meanwhile. Whatever it calls back into the page must first check that the page is still there.
 */
fun CoroutineScope.launchToTheEnd(block: suspend CoroutineScope.() -> Unit): Job =
    launch { withContext(NonCancellable, block) }
