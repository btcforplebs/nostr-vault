// "In voice now" on a group's page (Apple Views/Groups/GroupPageVoiceCard.swift): who is in the voice room, and Join for
// members. Nothing while the room is empty. Someone outside your web gets the group's picture, as in the chat's strip.
import { Avatar } from "../../components/Avatar.jsx"
import { MessageName } from "../../components/MessageName.jsx"
import { LivePill } from "../../components/GroupLive.jsx"
import { GroupVoiceJoin, inVoice, useVoiceRoom, voiceBarLine } from "../../components/GroupVoiceBar.jsx"
import { GroupDisc } from "../../components/GroupVoiceMiniBar.jsx"
import { voiceFaceShown } from "../../net/voice-minimise.js"

export function GroupPageVoiceCard({ st, groupRef: ref, name, inGroup, canSign, trust, onOpenRoom }) {
  const room = useVoiceRoom()
  const people = inVoice(st, ref, room), inRoom = !!voiceBarLine(st, ref, room)?.inRoom
  if (!people.length) return null
  return (
    <section class="gp-card gp-voice" aria-label="Voice room">
      <div class="gp-voice-head">
        <h4>{inRoom ? "You're in voice" : "In voice now"}</h4><LivePill n={people.length} />
        {inGroup && <GroupVoiceJoin st={st} groupRef={ref} canSign={canSign} onOpen={() => onOpenRoom(!inRoom)} />}
      </div>
      <ul class="gp-voice-people">
        {people.map(pk => (
          <li key={pk}><a href={`#/profile/${pk}`}>
            {voiceFaceShown(pk, trust) ? <Avatar pubkey={pk} size={48} liveTap={false} /> : <GroupDisc name={name} picture={st?.info?.picture ?? ""} size={48} />}
            <span class="gp-voice-name"><MessageName pubkey={pk} /></span>
          </a></li>
        ))}
      </ul>
    </section>
  )
}
