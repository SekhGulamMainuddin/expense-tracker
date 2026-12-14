# On-device AI (flutter_gemma): MediaPipe and LiteRT are reached through JNI
# and reflection, so R8 must not strip or rename them.
-keep class com.google.mediapipe.** { *; }
-dontwarn com.google.mediapipe.**
-keep class com.google.protobuf.** { *; }
-dontwarn com.google.protobuf.**

# Annotations MediaPipe references but never needs at run time.
-dontwarn com.google.auto.value.extension.memoized.Memoized
