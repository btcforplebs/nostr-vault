package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.data.model.groups.GroupRef

/**
 * Starts or stops reading the chat of a group we're not in: read only while
 * its page is open ([GroupService.preview]) and its 39000 says it isn't
 * private, and forgotten when either ends. No alerts come from it
 * ([GroupService.arrivals] is for groups we're in). A group we're in is
 * [GroupService.apply]'s. Runs on [GroupService.main].
 * Apple twin: GroupService+Requests.followPageChat.
 */
internal fun GroupService.followPageChat(ref: GroupRef) {
    if (isMember(ref)) return
    if (GroupPage.readsChat(isMember = false, isPrivate = states.value[ref]?.info?.isPrivate, open = ref in previews)) {
        watch(ref, content = true)
        return
    }
    val reading = subscriptions.filterValues { it.ref == ref && it.role == GroupService.SubRole.CONTENT }.keys.toList()
    if (reading.isEmpty()) return
    for (id in reading) {
        sockets[ref.relayUrl]?.unsubscribe(id)
        subscriptions.remove(id)
        liveSubs -= id
    }
    timelines.remove(ref)
    update(ref) {
        it.copy(
            messages = emptyList(), reactions = emptyList(), loaded = false,
            problem = it.problem.takeUnless { _ -> it.chatProblem }, chatProblem = false,
        )
    }
}
