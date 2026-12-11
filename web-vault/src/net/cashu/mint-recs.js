// Who you follow recommends which mints (NIP-87 kind 38000, k 38172), read from your relays for the set-up list.
// Twin of the iPhone's MintRecommendationLoader.swift (A3 #3531): authors in chunks of 250, at most 6 relays.
import { pool } from "../pool.js"
import { CASHU_MINT_KIND, RECOMMENDATION_KIND, recommendCounts } from "./mints.js"

const CHUNK = 250
const MAX_RELAYS = 6

export async function loadMintCounts({ follows = [], relays = [], query = (r, f) => pool.querySync(r, f, { maxWait: 6000 }) }) {
  const authors = [...new Set(follows.map(f => String(f).toLowerCase()))].sort()
  const urls = [...new Set(relays)].filter(r => /^wss:\/\//.test(r)).slice(0, MAX_RELAYS)
  if (!authors.length || !urls.length) return {}
  const batches = []
  for (let i = 0; i < authors.length; i += CHUNK) batches.push(authors.slice(i, i + CHUNK))
  const found = await Promise.all(batches.map(batch =>
    query(urls, { kinds: [RECOMMENDATION_KIND], "#k": [String(CASHU_MINT_KIND)], authors: batch, limit: 500 }).catch(() => [])))
  return recommendCounts(found.flat(), authors)
}
