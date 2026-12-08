package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupPresenceFaces
import com.nostrvault.ui.components.AvatarImage
import com.nostrvault.ui.theme.SecondaryGroupedBg

/**
 * The overlapping faces in a group chat's "In voice" and "Active recently"
 * strips. Someone outside your web gets the group's picture, drawn directly
 * (never under their key), so their own picture is never fetched
 * ([GroupPresenceFaces]). Apple twin: GroupPresenceStrip.face(_:).
 */
@Composable
internal fun GroupPresenceFaceRow(
    pubkeys: List<String>,
    profiles: Map<String, FeedProfile>,
    groupPicture: String?,
    trusted: Set<String>,
    blocked: Set<String>,
    own: Set<String>,
    size: Dp = 18.dp,
    modifier: Modifier = Modifier,
) {
    val faces = GroupPresenceFaces.faces(pubkeys, trusted, blocked, own)
    if (faces.isEmpty()) return
    Row(verticalAlignment = Alignment.CenterVertically, modifier = modifier) {
        faces.forEachIndexed { index, face ->
            Box(
                Modifier
                    .offset(x = (-4).dp * index)
                    .zIndex((faces.size - index).toFloat())
                    .border(1.dp, SecondaryGroupedBg, CircleShape)
                    .clip(CircleShape),
            ) {
                when (face) {
                    is GroupPresenceFaces.Face.Own -> AvatarImage(
                        url = profiles[face.pubkey]?.pictureURL,
                        pubkey = face.pubkey,
                        size = size,
                        displayName = profiles[face.pubkey]?.bestName,
                    )
                    GroupPresenceFaces.Face.Group -> GroupPicture(groupPicture, size)
                }
            }
        }
    }
}
