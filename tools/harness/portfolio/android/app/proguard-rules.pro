# Keep kotlinx.serialization serializers and metadata for domain and packet models.
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt

-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}

-keep,includedescriptorclasses class com.sza.pqcontrol.domain.model.**$$serializer { *; }
-keepclassmembers class com.sza.pqcontrol.domain.model.** {
    *** Companion;
}
-keepclasseswithmembers class com.sza.pqcontrol.domain.model.** {
    kotlinx.serialization.KSerializer serializer(...);
}
