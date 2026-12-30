// Settings › Send feedback (Apple Models/FeedbackForm.swift, the same questions, words and message): five optional
// questions that become one private message to the Nostr Vault account. Pure, for tests.

/** The Nostr Vault account (npub1fa05cayzx9xze32d2nhxnp7vhf42mkvpf9zr8xa9keq35tlrps5q7k0z97).
 *  Not the developer's own npub that Settings shows for abuse reports (SUPPORT_NPUB). */
export const FEEDBACK_RECIPIENT = "4f5f4c7482314c2cc54d54ee6987ccba6aadd9814944339ba5b6411a2fe30c28"

export const FEEDBACK_QUESTIONS = [
  { id: "tried", text: "What did you try, and on which device?" },
  { id: "worked", text: "What worked well?" },
  { id: "broke", text: "What broke or felt wrong? Which step?" },
  { id: "confusing", text: "What felt slow or confusing?" },
  { id: "next", text: "One thing you'd want next." },
]

export const FEEDBACK_INTRO = "Answer any of these. It goes to Nostr Vault as a private message from your account, and a copy stays in your Messages."

/** "Nostr Vault 3.5.4, Web" or "…, Linux" (the app as NV for Linux serves it): the form shows it word for word. */
export const feedbackDeviceLine = (version, { linux = false } = {}) => `Nostr Vault ${version}, ${linux ? "Linux" : "Web"}`

const answer = (answers, id) => String(answers?.[id] ?? "").trim()

/** One answer is enough to send. */
export const feedbackAnswered = answers => FEEDBACK_QUESTIONS.some(q => answer(answers, q.id))

/** The answered questions in order, then the device line unless it's switched off. Nothing that isn't on the form is
 *  ever added. -> the message, or null with no answer. */
export function feedbackMessage(answers, { device = "", addsDevice = true } = {}) {
  if (!feedbackAnswered(answers)) return null
  const parts = FEEDBACK_QUESTIONS.filter(q => answer(answers, q.id)).map(q => `${q.text}\n${answer(answers, q.id)}`)
  if (addsDevice && device) parts.push(device)
  return ["Nostr Vault feedback", ...parts].join("\n\n")
}
