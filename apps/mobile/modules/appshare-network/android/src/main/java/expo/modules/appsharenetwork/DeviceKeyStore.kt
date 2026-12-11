package expo.modules.appsharenetwork

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import sill.protocol.DeviceIdentity
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.spec.ECGenParameterSpec

/**
 * This device's TLS identity, held by AndroidKeyStore. The private key is
 * generated there and never leaves it. The alias is chosen by
 * [DeviceIdentityPolicy]; an unreadable keystore is an error, never a
 * fallback to a key in plain storage.
 */
class DeviceKeyStore(context: Context) {
  private val app = context.applicationContext
  private val alias: String = DeviceIdentityPolicy.aliasFor(app.packageName)

  val identity: DeviceIdentity by lazy { loadOrCreate() }

  @Synchronized
  private fun loadOrCreate(): DeviceIdentity {
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    if (!store.containsAlias(alias)) {
      val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore")
      generator.initialize(
        KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
          .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
          .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
          .build(),
      )
      generator.generateKeyPair()
    }
    val privateKey = store.getKey(alias, null) as PrivateKey
    val publicKey = store.getCertificate(alias).publicKey
    return DeviceIdentity.fromKeys(privateKey, publicKey)
  }
}
