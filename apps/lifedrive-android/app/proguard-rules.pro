# Android Gradle Plugin and library consumer rules preserve manifest components,
# WorkManager workers, Compose metadata, and cryptography providers. Keep this
# file for app-specific rules if future reflection-based integrations need them.

# libVLC's native code calls back into its Java classes by name, and its AAR
# ships no consumer rules, so R8 must leave them as they are.
-keep class org.videolan.libvlc.** { *; }
