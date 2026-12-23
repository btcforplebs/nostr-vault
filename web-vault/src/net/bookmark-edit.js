// One change to one bookmark on kind 10003, public or in the encrypted private part: the menu's items, what each
// writes, and what may be published for it (iPhone BookmarkList.Change and .edited; Android BookmarkEdit.kt). Pure:
// the signer comes in as `decrypt` and `encrypt`; reading and publishing the list is bookmarks.js.
import { contains, entryOfTag, tagOf, toggled } from "./bookmark-entries.js"
import { isNip04 } from "./blocks.js"
import { openPart, sealPart } from "./private-list-part.js"

/** A menu tap -> what the person is told once it is saved.
 *  add: in the public tags; one found in the private part stays there. remove: out of the public tags.
 *  makePrivate: in the private part only, new or moved. makePublic: in the public tags only.
 *  removePrivate: out of the private part. */
export const CHANGE_DONE = {
  add: "Bookmarked",
  remove: "Bookmark removed",
  makePrivate: "Bookmarked privately",
  makePublic: "Bookmark is public now",
  removePrivate: "Private bookmark removed",
}

/** The items a note gets, by bookmark-entries.js menuState, in the iPhone's words and order (BookmarkMenuItem.swift). */
export const MENU_ITEMS = {
  add: [["Bookmark", "add"], ["Bookmark privately", "makePrivate"]],
  remove: [["Remove Bookmark", "remove"], ["Make bookmark private", "makePrivate"]],
  privately: [["Remove private bookmark", "removePrivate"], ["Make bookmark public", "makePublic"]],
}

/** Why nothing was published. */
export const CANNOT_OPEN = "Your private bookmarks couldn't be opened, so nothing was changed"
export const CANNOT_SEAL = "Your signer couldn't encrypt the bookmark, so nothing was changed"

/**
 * `change` made to the newest list's `tags` and encrypted `content`. -> { tags, content, held } to publish, or
 * { unchanged, held } (the list already says so), { alreadyPrivate, held } ("add" on a private bookmark: left private)
 * or { error }: nothing may be published. `held` is the private part as opened on the way, null when it wasn't. Every
 * other tag, public or private, goes back as it was, and a move is this one list.
 *
 * The private part goes back in the encryption it came in (NIP-04 or NIP-44; a first one is NIP-44). An emptied one is
 * sealed as "[]", not dropped, so the vault doesn't take it for a wipe. `checkedNotPrivate`: this very list was opened
 * and `entry` isn't in its private part, so "add" needn't ask the signer again.
 */
export async function editedBookmarks({ tags, content }, entry, change, { decrypt, encrypt, checkedNotPrivate = false }) {
  const result = (newTags, newContent, held) =>
    newContent === content && JSON.stringify(newTags) === JSON.stringify(tags) ? { unchanged: true, held } : { tags: newTags, content: newContent, held }
  const without = toggled(tags, entry, false), withIt = toggled(tags, entry, true)
  if (change === "remove") return result(without, content, null)
  // Already public, or known not to be private: no need to look.
  if (change === "add" && (checkedNotPrivate || withIt === tags)) return result(withIt, content, null)

  // It may hold this very entry: added unseen, a private bookmark would show to everyone.
  const held = await openPart(content, decrypt)
  if (!held) return { error: CANNOT_OPEN }
  if (change === "add") return contains(held, entry) ? { alreadyPrivate: true, held } : result(withIt, content, held)

  let newTags = tags, newHeld = toggled(held, entry, false)
  if (change === "makePrivate") {
    newTags = without
    // The public tag moves as it is, relay hint included.
    newHeld = contains(held, entry) ? held : [...held, tags.find(t => entryOfTag(t) === entry) ?? tagOf(entry)]
  } else if (change === "makePublic") newTags = withIt // only the id or address, never what else the private tag said
  if (JSON.stringify(newHeld) === JSON.stringify(held)) return result(newTags, content, held)
  const sealed = await sealPart(newHeld, isNip04(content), { decrypt, encrypt })
  return sealed ? result(newTags, sealed, newHeld) : { error: CANNOT_SEAL }
}
