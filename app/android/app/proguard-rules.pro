# Preserve ML Kit Digital Ink component registrars & JNI bindings under R8 full mode
-keep class com.google.mlkit.** { *; }
-keep class com.google.firebase.components.** { *; }
-keepclassmembers class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}

# Preserve AndroidX Room / WorkManager reflection constructors used by ML Kit downloader
-keep class androidx.work.** { *; }
-keep class androidx.room.** { *; }
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class * extends androidx.work.ListenableWorker { public <init>(...); }

# Preserve Sherpa-ONNX JNI classes and native callbacks
-keep class com.k2fsa.sherpa.onnx.** { *; }
