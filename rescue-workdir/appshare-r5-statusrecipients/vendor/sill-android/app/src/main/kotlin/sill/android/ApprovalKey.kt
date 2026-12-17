package sill.android

import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.security.Signature
import java.security.spec.ECGenParameterSpec

/**
 * The sudo approval key. StrongBox and fingerprint only.
 * This is not the TLS key `dev.appshare.android.device-key`.
 */
object ApprovalKey {
    const val aliasPrefix = "dev.appshare.android.approval-key."

    fun strongBoxAvailable(packageManager: PackageManager): Boolean =
        packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)

    /** False when StrongBox is missing. There is no TEE fallback. */
    fun generate(macID: String, packageManager: PackageManager): Boolean {
        if (!strongBoxAvailable(packageManager)) return false
        val generator = java.security.KeyPairGenerator.getInstance("EC", "AndroidKeyStore")
        val builder = KeyGenParameterSpec.Builder(
            aliasPrefix + macID,
            KeyProperties.PURPOSE_SIGN,
        )
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
            .setUnlockedDeviceRequired(true)
            .setIsStrongBoxBacked(true)
        if (Build.VERSION.SDK_INT >= 30) {
            builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        }
        generator.initialize(builder.build())
        generator.generateKeyPair()
        return true
    }

    fun signature(macID: String): Signature? {
        val key = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            .getKey(aliasPrefix + macID, null) ?: return null
        return Signature.getInstance("SHA256withECDSA").apply { initSign(key as java.security.PrivateKey) }
    }

    /** The certificate's X.509 SPKI, or null when this Mac has no approval key. */
    fun spki(macID: String): ByteArray? = try {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.getCertificate(aliasPrefix + macID)?.publicKey?.encoded
    } catch (_: Exception) {
        null
    }
}
