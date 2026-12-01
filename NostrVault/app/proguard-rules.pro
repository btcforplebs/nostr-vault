# Nostr Vault ProGuard Rules

# Keep JNI bridge methods (called from native code)
-keep class com.nostrvault.relay.HavenBridge { *; }
# libnvtranslate.so binds to these names (Translate post)
-keep class com.nostrvault.service.translate.BergamotNative { *; }
-keep class com.nostrvault.fips.FipsBridge { *; }

# Keep Kotlin serialization
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class com.nostrvault.**$$serializer { *; }
-keepclassmembers class com.nostrvault.** {
    *** Companion;
}
-keepclasseswithmembers class com.nostrvault.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# Keep data classes used with serialization
-keep class com.nostrvault.data.model.** { *; }
-keep class com.nostrvault.relay.HavenConfig { *; }

# Calls: libwebrtc calls back into these classes from native code by name.
-keep class org.webrtc.** { *; }
-dontwarn org.webrtc.**
