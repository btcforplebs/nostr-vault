package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedNote

/** A repost on this profile: a kind 6, resolved to its original or still bare. */
internal val FeedNote.isProfileRepost: Boolean get() = kind == 6 || repostedBy != null

/**
 * This person's own pictures and video, from posts and replies alike. A
 * repost's media is someone else's, so it stays out.
 */
internal val FeedNote.isProfileMedia: Boolean get() = mediaURLs.isNotEmpty() && !isProfileRepost
