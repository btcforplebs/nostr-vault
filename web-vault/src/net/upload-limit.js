// The largest file this page will upload. A file is read whole into memory to hash it, so a multi-GB video would take
// the tab down (Tron, #938), and the browser can't make a video smaller first. 100 MB is also about what public Blossom
// servers take. iOS has no such cap.
export const MAX_UPLOAD_BYTES = 100_000_000
export const VIDEO_TOO_BIG = "That video is too big to post (at most 100 MB). Try a shorter clip."
