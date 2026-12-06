package com.nostrvault.service

    internal fun NostrService.reportEventImpl(eventId: String, pubkey: String, reason: String, description: String? = null) {
        val tags = ReportTags.event(eventId, pubkey, reason)
        signAndPost(kind = 1984, content = description ?: "", tags = tags)
    }

    internal fun NostrService.reportUserImpl(pubkey: String, reason: String, description: String? = null) {
        val tags = ReportTags.user(pubkey, reason)
        signAndPost(kind = 1984, content = description ?: "", tags = tags)
    }
