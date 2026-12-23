package com.nostrvault.setup

import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.URL

/** Looks a name@domain (NIP-05) up on its domain. Sign-in and Settings › Add Account share it. */
internal object Nip05Lookup {
    sealed class Result {
        data class Found(val npub: String) : Result()
        /** [message] says what went wrong, ready to show. */
        data class Failed(val message: String) : Result()
    }

    suspend fun resolve(input: String): Result = withContext(Dispatchers.IO) {
        try {
            val lowered = input.lowercase().trim()
            val user: String
            val domain: String
            if (lowered.contains("@")) {
                val parts = lowered.split("@", limit = 2)
                if (parts.size != 2 || parts[0].isEmpty() || parts[1].isEmpty()) {
                    return@withContext Result.Failed("Invalid NIP-05 format. Use user@domain.com")
                }
                user = parts[0]
                domain = parts[1]
            } else {
                // Bare domain — implies _@domain
                user = "_"
                domain = lowered
            }

            if (!domain.contains(".")) {
                return@withContext Result.Failed("Invalid NIP-05 format. Use user@domain.com")
            }

            val url = URL("https://$domain/.well-known/nostr.json?name=$user")
            val responseText = url.readText()
            val json = JSONObject(responseText)
            val names = json.optJSONObject("names")
                ?: return@withContext Result.Failed("Name not found on that domain")

            val hexPubkey = names.optString(user)
            if (hexPubkey.isNullOrEmpty() || hexPubkey.length != 64) {
                return@withContext Result.Failed("Name not found on that domain")
            }

            val npub = HavenBridge.hexToNpub(hexPubkey)
                ?: return@withContext Result.Failed("Server returned an invalid public key")

            Result.Found(npub)
        } catch (e: Exception) {
            Result.Failed("Could not resolve NIP-05: ${e.localizedMessage ?: "Network error"}")
        }
    }
}
