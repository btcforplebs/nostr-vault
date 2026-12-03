// napplet:profile/show answered by the shell for a pane without the Reader (the Messages napplet's tapped @name).
/** The shell's napplet:profile/show for the Messages napplet: a pubkey opens `go(pk)`; anything else is refused. */
export const profileShow = go => ({ id: "shell-profile-show", title: "Profile", archetype: "profile", actions: ["show"], conventions: [], deliver: p => {
  if (!/^[0-9a-f]{64}$/.test(p?.pubkey ?? "")) return { ok: false, error: "not a pubkey" }
  go(p.pubkey)
  return { ok: true }
} })
