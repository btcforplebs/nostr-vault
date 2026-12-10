package com.nostrvault.relay

import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/** No S3 keys in nostrvault_config.json any more (XSS check A3): an old file's are read past and not written back. */
class NoS3ConfigTest {
    private val json = Json { ignoreUnknownKeys = true; prettyPrint = true }

    @Test
    fun `an old config with S3 keys loads and saves without them`() {
        val old = """{"ownerNpub":"npub1owner","backupProvider":"s3","s3AccessKeyId":"AKIAOLD","s3SecretKey":"oldsecret","s3Endpoint":"https://s3.example","s3Region":"us-east-1","s3BucketName":"b"}"""
        val cfg = json.decodeFromString(HavenConfig.serializer(), old)
        assertEquals("npub1owner", cfg.ownerNpub)
        val saved = json.encodeToString(HavenConfig.serializer(), cfg)
        for (k in listOf("s3AccessKeyId", "s3SecretKey", "s3Endpoint", "s3Region", "s3BucketName")) assertFalse(k, k in saved)
        assertFalse("oldsecret" in saved)
        assertFalse("AKIAOLD" in saved)
    }
}
