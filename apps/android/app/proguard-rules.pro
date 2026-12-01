# Serialization & DTOs
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,RuntimeVisibleAnnotations
-keepclassmembers class * {
    @kotlinx.serialization.SerialName <fields>;
}
-keep,includedescriptorclasses class com.openvibes.notessync.data.remote.**$$serializer { *; }
-keepclassmembers class com.openvibes.notessync.data.remote.** {
    *** Companion;
    kotlinx.serialization.KSerializer serializer(...);
}
-keep @kotlinx.serialization.Serializable class com.openvibes.notessync.data.remote.** { *; }

# Room database, entities, FTS4, and DAOs
-keep class * extends androidx.room.RoomDatabase
-keep class com.openvibes.notessync.data.local.NotesDatabase_Impl { *; }
-keep @androidx.room.Entity class com.openvibes.notessync.data.local.** { *; }
-keep @androidx.room.Dao interface com.openvibes.notessync.data.local.** { *; }
-keepclassmembers class com.openvibes.notessync.data.local.PageEntity { *; }
-keepclassmembers class com.openvibes.notessync.data.local.PageFtsEntity { *; }

# WorkManager workers (instantiated by reflection)
-keep class * extends androidx.work.ListenableWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class * extends androidx.work.CoroutineWorker {
    public <init>(android.content.Context, androidx.work.WorkerParameters);
}
-keep class com.openvibes.notessync.data.sync.SyncWorker { *; }

# OkHttp / Okio / Animal Sniffer warnings
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.animal_sniffer.**
