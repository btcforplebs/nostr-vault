// True around the posts a thread's "Thread contains muted words" row was opened to show (FeedRows.jsx): a muted word
// hides none of them, nor the post one of them answers. A muted person's stays hidden all the same.
import { createContext } from "preact"

export const MutedOpen = createContext(false)
