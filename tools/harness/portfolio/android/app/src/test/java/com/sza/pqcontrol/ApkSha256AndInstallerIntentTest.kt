package com.sza.pqcontrol

import com.sza.pqcontrol.domain.build.ApkHashVerificationResult
import com.sza.pqcontrol.domain.build.ApkInstallLaunchDecision
import com.sza.pqcontrol.domain.build.ApkInstallPlanner
import com.sza.pqcontrol.domain.build.ApkSha256Verifier
import com.sza.pqcontrol.domain.build.BuildFailureKind
import com.sza.pqcontrol.domain.build.RemoteBuildArtifactMetadata
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

class ApkSha256AndInstallerIntentTest {
    private val ruText = XmlAppText("values-ru")

    @Test
    fun verifiesMatchingSha256SidecarAndAllowsInstall() {
        val dir = Files.createTempDirectory("apk-verify-ok-").toFile()
        try {
            val apkFile = File(dir, "sample-debug.apk")
            val bytes = "synthetic-apk-ok-bytes".toByteArray(Charsets.UTF_8)
            apkFile.writeBytes(bytes)
            val hash = sha256Hex(bytes)

            val result = ApkSha256Verifier.verifyAndEnforce(
                appText = ruText,
                apkFile = apkFile,
                expectedHashOrSidecar = "$hash  sample-debug.apk\n",
                expectedFileName = "sample-debug.apk",
            )
            assertTrue(result is ApkHashVerificationResult.Verified)
            val verified = result as ApkHashVerificationResult.Verified
            assertEquals(hash, verified.actualSha256)
            assertEquals(bytes.size.toLong(), verified.fileBytes)
            assertTrue(apkFile.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun deletesApkAndRefusesInstallOnSha256MismatchOrMissingHash() {
        val dir = Files.createTempDirectory("apk-verify-bad-").toFile()
        try {
            val mismatchApk = File(dir, "tampered.apk")
            mismatchApk.writeBytes("tampered-payload".toByteArray(Charsets.UTF_8))
            val wrongHash = "0".repeat(64)

            val mismatchResult = ApkSha256Verifier.verifyAndEnforce(
                appText = ruText,
                apkFile = mismatchApk,
                expectedHashOrSidecar = "$wrongHash  tampered.apk",
                expectedFileName = "tampered.apk",
            )
            assertTrue(mismatchResult is ApkHashVerificationResult.Mismatch)
            assertTrue((mismatchResult as ApkHashVerificationResult.Mismatch).deletedFile)
            assertFalse("Mismatched APK must be deleted", mismatchApk.exists())

            val missingHashApk = File(dir, "unsigned.apk")
            missingHashApk.writeBytes("missing-hash-payload".toByteArray(Charsets.UTF_8))
            val missingResult = ApkSha256Verifier.verifyAndEnforce(
                appText = ruText,
                apkFile = missingHashApk,
                expectedHashOrSidecar = "   ",
                expectedFileName = "unsigned.apk",
            )
            assertTrue(missingResult is ApkHashVerificationResult.MissingHash)
            assertTrue((missingResult as ApkHashVerificationResult.MissingHash).deletedFile)
            assertTrue(missingResult.reason.contains("удалён"))
            assertFalse("APK without sidecar hash must be deleted", missingHashApk.exists())

            val unverifiedMeta = RemoteBuildArtifactMetadata(
                projectKey = "sample_mob",
                buildId = "b-1",
                version = "261225.18",
                fileName = "tampered.apk",
                sizeBytes = 10L,
                expectedSha256 = wrongHash,
                sidecarFileName = "tampered.apk.sha256",
                deliveredAtEpochMs = 1L,
                localApkPath = mismatchApk.absolutePath,
                verifiedSha256 = null,
                isVerified = false,
            )
            val installDecision = ApkInstallPlanner.planInstall(
                appText = ruText,
                artifact = unverifiedMeta,
                apkFile = mismatchApk,
                cacheSubdir = dir,
                applicationId = "com.sza.pqcontrol.debug",
                sdkInt = 34,
                canRequestPackageInstalls = true,
                contentUriProvider = { _, authority -> "content://$authority/remote_builds/tampered.apk" },
            )
            assertTrue(installDecision is ApkInstallLaunchDecision.Refused)
            assertEquals(BuildFailureKind.SHA256_MISSING, (installDecision as ApkInstallLaunchDecision.Refused).failureKind)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun requestsUnknownSourcesPermissionJustInTimeOnlyOnInstallTap() {
        val dir = Files.createTempDirectory("apk-jit-perm-").toFile()
        try {
            val apkFile = File(dir, "sample-debug.apk")
            val bytes = "verified-apk-bytes".toByteArray(Charsets.UTF_8)
            apkFile.writeBytes(bytes)
            val hash = sha256Hex(bytes)
            val meta = RemoteBuildArtifactMetadata(
                projectKey = "sample_mob",
                buildId = "b-9",
                version = "261225.18",
                fileName = "sample-debug.apk",
                sizeBytes = bytes.size.toLong(),
                expectedSha256 = hash,
                sidecarFileName = "sample-debug.apk.sha256",
                deliveredAtEpochMs = 10L,
                localApkPath = apkFile.absolutePath,
                verifiedSha256 = hash,
                isVerified = true,
            )

            val decision = ApkInstallPlanner.planInstall(
                appText = ruText,
                artifact = meta,
                apkFile = apkFile,
                cacheSubdir = dir,
                applicationId = "com.sza.pqcontrol.debug",
                sdkInt = 33,
                canRequestPackageInstalls = false,
                contentUriProvider = { _, authority -> "content://$authority/remote_builds/sample-debug.apk" },
            )
            assertTrue(decision is ApkInstallLaunchDecision.RequestUnknownSourcesPermission)
            val request = decision as ApkInstallLaunchDecision.RequestUnknownSourcesPermission
            assertEquals(ApkInstallPlanner.ACTION_MANAGE_UNKNOWN_APP_SOURCES, request.settingsAction)
            assertEquals("package:com.sza.pqcontrol.debug", request.settingsUri)
            assertTrue(request.reason.contains("неизвестных источников"))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun preparesScopedFileProviderContentUriIntentWithReadGrantAndRefusesFileUri() {
        val dir = Files.createTempDirectory("apk-intent-").toFile()
        try {
            val apkFile = File(dir, "sample-debug.apk")
            val bytes = "verified-apk-bytes-2".toByteArray(Charsets.UTF_8)
            apkFile.writeBytes(bytes)
            val hash = sha256Hex(bytes)
            val meta = RemoteBuildArtifactMetadata(
                projectKey = "sample_mob",
                buildId = "b-12",
                version = "261225.18",
                fileName = "sample-debug.apk",
                sizeBytes = bytes.size.toLong(),
                expectedSha256 = hash,
                sidecarFileName = "sample-debug.apk.sha256",
                deliveredAtEpochMs = 12L,
                localApkPath = apkFile.absolutePath,
                verifiedSha256 = hash,
                isVerified = true,
            )

            val modernDecision = ApkInstallPlanner.planInstall(
                appText = ruText,
                artifact = meta,
                apkFile = apkFile,
                cacheSubdir = dir,
                applicationId = "com.sza.pqcontrol.debug",
                sdkInt = 34,
                canRequestPackageInstalls = true,
                contentUriProvider = { _, authority -> "content://$authority/remote_builds/sample-debug.apk" },
            )
            assertTrue(modernDecision is ApkInstallLaunchDecision.LaunchInstaller)
            val modernSpec = (modernDecision as ApkInstallLaunchDecision.LaunchInstaller).intentSpec
            assertEquals(ApkInstallPlanner.ACTION_VIEW, modernSpec.action)
            assertEquals(ApkInstallPlanner.APK_MIME_TYPE, modernSpec.mimeType)
            assertTrue(modernSpec.grantReadUriPermission)
            assertTrue(modernSpec.newTaskFlag)
            assertTrue(modernSpec.contentUri.startsWith("content://com.sza.pqcontrol.debug.fileprovider/"))

            val api24Decision = ApkInstallPlanner.planInstall(
                appText = ruText,
                artifact = meta,
                apkFile = apkFile,
                cacheSubdir = dir,
                applicationId = "com.sza.pqcontrol.debug",
                sdkInt = 24,
                canRequestPackageInstalls = false,
                contentUriProvider = { _, authority -> "content://$authority/remote_builds/sample-debug.apk" },
            )
            assertTrue(api24Decision is ApkInstallLaunchDecision.LaunchInstaller)
            assertEquals(
                ApkInstallPlanner.ACTION_INSTALL_PACKAGE,
                (api24Decision as ApkInstallLaunchDecision.LaunchInstaller).intentSpec.action,
            )

            val fileUriRefused = ApkInstallPlanner.planInstall(
                appText = ruText,
                artifact = meta,
                apkFile = apkFile,
                cacheSubdir = dir,
                applicationId = "com.sza.pqcontrol.debug",
                sdkInt = 34,
                canRequestPackageInstalls = true,
                contentUriProvider = { file, _ -> "file://${file.absolutePath}" },
            )
            assertTrue(fileUriRefused is ApkInstallLaunchDecision.Refused)
            val refused = fileUriRefused as ApkInstallLaunchDecision.Refused
            assertEquals(BuildFailureKind.INSTALL_UNAVAILABLE, refused.failureKind)
            assertTrue(refused.reason.contains("file://"))
        } finally {
            dir.deleteRecursively()
        }
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }
}
