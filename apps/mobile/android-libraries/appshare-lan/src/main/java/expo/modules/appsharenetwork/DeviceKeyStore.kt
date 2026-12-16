package expo.modules.appsharenetwork

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import sill.protocol.DeviceIdentity
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec

/**
 * This device's TLS identity, held by AndroidKeyStore. The private key is
 * generated there and never leaves it.
 *
 * A session reads [identityIfPresent] and never creates a key: after a backup
 * restore (the key is device-bound and gone) it fails closed instead of
 * minting one the Mac has never trusted. Only a pairing attempt, holding a
 * live bridge, calls [identity].
 */
class DeviceKeyStore(context: Context) {
  private val app = context.applicationContext
  private val signer = signerSha256()
  private val alias: String = DeviceIdentityPolicy.aliasFor(app.packageName, signer)

  // Only confirmed absence can return null. An unreadable existing alias never permits generation.
  // Creating the key asks [allowed] first, under this same lock: an ended attempt makes no key.
  @Synchronized
  fun checkedHomeIdentity(createIfAbsent: Boolean = false, allowed: () -> Boolean = { true }): DeviceIdentity? {
    check(app.packageName == DeviceIdentityPolicy.NATIVE_DEBUG_PACKAGE &&
      signer == DeviceIdentityPolicy.SIGNER_318 && signerSha256() == signer)
    val store = keyStore()
    if (!store.containsAlias(alias)) {
      if (!createIfAbsent || !allowed()) return null
      generate()
    }
    val key = checkNotNull(store.getKey(alias, null) as? PrivateKey)
    val cert = checkNotNull(store.getCertificate(alias) as? X509Certificate)
    return DeviceIdentity.fromKeys(key, cert.publicKey).also {
      it.certificate.verify(cert.publicKey)
    }
  }

  /** The saved key, or null when this install has none. Never creates. */
  fun identityIfPresent(): DeviceIdentity? = synchronized(this) { load(create = false) }

  /** Pairing only: creates the key when absent, then reads it back. */
  fun identity(): DeviceIdentity = synchronized(this) { load(create = true)!! }

  /** Forgets the key. Used by reset, after the pairing records were cleared. */
  fun delete(): Boolean = synchronized(this) {
    val store = keyStore()
    if (!store.containsAlias(alias)) return true
    store.deleteEntry(alias)
    !store.containsAlias(alias)
  }

  private fun load(create: Boolean): DeviceIdentity? {
    val store = keyStore()
    if (!store.containsAlias(alias)) {
      if (!create) return null
      generate()
    }
    val key = try { store.getKey(alias, null) as? PrivateKey } catch (_: Exception) { null }
    val certificate = try { store.getCertificate(alias) as? X509Certificate } catch (_: Exception) { null }
    if (key == null || certificate == null) {
      if (!create) return null
      throw IllegalStateException("The device key could not be read back.")
    }
    return DeviceIdentity.fromKeys(key, certificate.publicKey)
  }

  private fun generate() {
    val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
    generator.initialize(
      KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
        .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
        .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
        .build(),
    )
    generator.generateKeyPair()
  }

  private fun keyStore(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

  private fun signerSha256(): String? {
    // signingInfo is API 28; the module floor is 30, but never touch it unguarded.
    if (Build.VERSION.SDK_INT < 28) return null
    return try {
      val info = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
      val signer = info.signingInfo?.apkContentsSigners?.singleOrNull() ?: return null
      MessageDigest.getInstance("SHA-256").digest(signer.toByteArray())
        .joinToString("") { "%02x".format(it) }
    } catch (_: Exception) {
      null
    }
  }
}
