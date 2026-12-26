import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.time.LocalDateTime

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// Date-time version derivation (no manual counters). Format: Y.YM.MDDH.Hmm and yyMMddHH * 10 + (mm / 10).
private fun computeDateTimeVersion(): Pair<String, Int> {
    val pinnedName = providers.gradleProperty("pqcontrol.versionName").orNull
    val pinnedCode = providers.gradleProperty("pqcontrol.versionCode").orNull
    if (pinnedName != null || pinnedCode != null) {
        val codeInt = pinnedCode?.toIntOrNull()
            ?: throw GradleException("pqcontrol.versionCode must be an integer when pqcontrol.versionName is pinned.")
        val nameVal = pinnedName?.takeIf { it.isNotBlank() }
            ?: throw GradleException("pqcontrol.versionName must be provided alongside pqcontrol.versionCode.")
        return nameVal to codeInt
    }
    val now = LocalDateTime.now()
    val yy = now.year % 100
    val mm = now.monthValue
    val dd = now.dayOfMonth
    val hh = now.hour
    val min = now.minute
    val digits = "%02d%02d%02d%02d%02d".format(yy, mm, dd, hh, min)
    val versionName = "${digits[0]}.${digits.substring(1, 3)}.${digits.substring(3, 6)}.${digits.substring(6, 9)}"
    val versionCode = ("%02d%02d%02d%02d".format(yy, mm, dd, hh).toInt() * 10) + (min / 10)
    return versionName to versionCode
}

val (derivedVersionName, derivedVersionCode) = computeDateTimeVersion()

android {
    namespace = "com.sza.pqcontrol"
    compileSdk = libs.versions.compile.sdk.get().toInt()

    defaultConfig {
        applicationId = providers.gradleProperty("pqcontrol.applicationId").get()
        minSdk = libs.versions.min.sdk.get().toInt()
        targetSdk = libs.versions.target.sdk.get().toInt()
        versionCode = derivedVersionCode
        versionName = derivedVersionName

        fun gradleProp(name: String): String =
            (providers.gradleProperty(name).orNull ?: "").trim().replace("\\", "\\\\").replace("\"", "\\\"")

        buildConfigField("String", "DEFAULT_PUBLIC_HOST", "\"${gradleProp("pqcontrol.defaultPublicHost")}\"")
        buildConfigField("String", "DEFAULT_LAN_ADDRESS", "\"${gradleProp("pqcontrol.defaultLanAddress")}\"")
        buildConfigField("String", "DEFAULT_PORT", "\"${gradleProp("pqcontrol.defaultPort")}\"")
        buildConfigField("String", "DEFAULT_CERT_FINGERPRINT", "\"${gradleProp("pqcontrol.defaultCertFingerprint")}\"")
        buildConfigField("String", "DEFAULT_SPKI_FINGERPRINT", "\"${gradleProp("pqcontrol.defaultSpkiFingerprint")}\"")
        buildConfigField("String", "PREPROVISIONED_DEVICE_ID", "\"${gradleProp("pqcontrol.preprovisionedDeviceId")}\"")
        buildConfigField("String", "PREPROVISIONED_DEVICE_NAME", "\"${gradleProp("pqcontrol.preprovisionedDeviceName")}\"")
        buildConfigField("String", "PREPROVISIONED_PRIVATE_KEY_B64", "\"${gradleProp("pqcontrol.preprovisionedPrivateKeyB64")}\"")
        buildConfigField("String", "PREPROVISIONED_PUBLIC_KEY_B64", "\"${gradleProp("pqcontrol.preprovisionedPublicKeyB64")}\"")
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-DEBUG"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    lint {
        fatal += "NewApi"
        checkDependencies = true
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    coreLibraryDesugaring(libs.desugar.jdk.libs)

    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.fragment)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material3.windowsizeclass)
    implementation(libs.androidx.compose.material.icons.core)
    implementation(libs.androidx.compose.material.icons.extended)

    implementation(libs.androidx.datastore.preferences)
    implementation(libs.androidx.work.runtime.ktx)
    implementation(libs.play.services.code.scanner)
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.serialization.json)

    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}

// PQ Control is an internal sideload-only companion app (CANONR-0944 section 4).
// Refuse Play Store bundle packaging tasks so it cannot be accidentally uploaded as a consumer app.
gradle.taskGraph.whenReady {
    val forbidden = allTasks.filter { task ->
        val name = task.name.lowercase()
        name.contains("bundlerelease") || name == "bundle" || name.contains("publish")
    }
    if (forbidden.isNotEmpty()) {
        throw GradleException(
            "PQ Control is internal sideload-only (never a public Play Store release). Refused task(s): " +
                forbidden.joinToString(", ") { it.path },
        )
    }
}
