package com.maharanitraders.core.auth

import androidx.biometric.BiometricManager
import androidx.fragment.app.FragmentActivity
import android.security.keystore.KeyPermanentlyInvalidatedException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The fingerprint gate's state machine, exercised against an in-memory
 * vault with plain AES-GCM (the JVM has no AndroidKeyStore) and a fake
 * prompter. The real Keystore key attributes and the system prompt are
 * covered by the Android instrumented path in CI only insofar as they
 * compile; the transitions and fail-closed rules are proven here.
 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class BiometricUnlockControllerTest {

  private lateinit var activity: FragmentActivity

  @Before
  fun setUp() {
    activity = Robolectric.buildActivity(FragmentActivity::class.java).create().get()
  }

  private class FakeVaultStore : BiometricVaultStore {
    var payload: ByteArray? = null
    var throwInvalidatedOnDecrypt = false
    private val key: SecretKey = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

    override suspend fun load(): ByteArray? = payload

    override suspend fun save(payload: ByteArray) {
      this.payload = payload
    }

    override suspend fun clear() {
      payload = null
    }

    override fun encryptCipher(): Cipher =
      Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }

    override fun decryptCipher(payload: ByteArray): Cipher {
      if (throwInvalidatedOnDecrypt) {
        throw KeyPermanentlyInvalidatedException("Key permanently invalidated")
      }
      val iv = payload.copyOfRange(0, 12)
      return Cipher.getInstance("AES/GCM/NoPadding").apply {
        init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
      }
    }
  }

  private class FakePrompter(var outcome: BiometricPromptOutcome) : BiometricPrompter {
    var cipherCalls = 0
    var plainCalls = 0

    override suspend fun authenticateWithCipher(
      activity: FragmentActivity,
      cipher: Cipher,
      title: String,
      subtitle: String,
    ): BiometricPromptOutcome {
      cipherCalls++
      return outcome
    }

    override suspend fun authenticate(
      activity: FragmentActivity,
      title: String,
      subtitle: String,
    ): BiometricPromptOutcome {
      plainCalls++
      return outcome
    }
  }

  private fun controller(
    store: FakeVaultStore,
    prompter: FakePrompter,
    availability: BiometricAvailability = BiometricAvailability.AVAILABLE,
  ) = BiometricUnlockControllerImpl(
    vaultStore = store,
    prompter = prompter,
    availabilityProvider = { availability },
    ioDispatcher = UnconfinedTestDispatcher(),
  )

  private fun FakeVaultStore.seedEnrolled() {
    val cipher = encryptCipher()
    payload = cipher.iv + cipher.doFinal(BIOMETRIC_SENTINEL)
  }

  @Test
  fun `refresh without a vault settles disabled`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    unlock.refresh()
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
    assertFalse(unlock.state.value.isEnrolled)
  }

  @Test
  fun `refresh with a vault settles locked`() = runTest {
    val store = FakeVaultStore().apply { seedEnrolled() }
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    unlock.refresh()
    assertEquals(BiometricUnlockState.Locked(), unlock.state.value)
    assertTrue(unlock.state.value.isEnrolled)
  }

  @Test
  fun `enroll success seals the sentinel and unlocks the gate`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertTrue(unlock.enroll(activity))
    assertNotNull(store.payload)
    assertEquals(BiometricUnlockState.Unlocked, unlock.state.value)
    // The sealed payload really decrypts back to the sentinel.
    val cipher = store.decryptCipher(store.payload!!)
    val plain = cipher.doFinal(store.payload!!.copyOfRange(12, store.payload!!.size))
    assertArrayEquals(BIOMETRIC_SENTINEL, plain)
  }

  @Test
  fun `enroll cancelled leaves the vault empty and the gate disabled`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.CANCELLED))
    assertFalse(unlock.enroll(activity))
    assertNull(store.payload)
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
  }

  @Test
  fun `enroll cancelled over an existing vault returns to unlocked`() = runTest {
    val store = FakeVaultStore()
    val prompter = FakePrompter(BiometricPromptOutcome.AUTHENTICATED)
    val unlock = controller(store, prompter)
    assertTrue(unlock.enroll(activity))
    prompter.outcome = BiometricPromptOutcome.CANCELLED
    assertFalse(unlock.enroll(activity))
    assertNotNull(store.payload)
    assertEquals(BiometricUnlockState.Unlocked, unlock.state.value)
  }

  @Test
  fun `enroll refuses without prompting when the device has no fingerprint enrolled`() = runTest {
    val store = FakeVaultStore()
    val prompter = FakePrompter(BiometricPromptOutcome.AUTHENTICATED)
    val unlock = controller(store, prompter, BiometricAvailability.NONE_ENROLLED)
    assertFalse(unlock.enroll(activity))
    assertEquals(0, prompter.cipherCalls)
    assertNull(store.payload)
  }

  @Test
  fun `unlock after a cold start opens the gate`() = runTest {
    val store = FakeVaultStore()
    val prompter = FakePrompter(BiometricPromptOutcome.AUTHENTICATED)
    val first = controller(store, prompter)
    assertTrue(first.enroll(activity))

    // Cold start: a fresh controller over the same vault.
    val cold = controller(store, prompter)
    cold.refresh()
    assertEquals(BiometricUnlockState.Locked(), cold.state.value)
    assertTrue(cold.unlock(activity))
    assertEquals(BiometricUnlockState.Unlocked, cold.state.value)
  }

  @Test
  fun `unlock cancelled returns to locked without an error`() = runTest {
    val store = FakeVaultStore().apply { seedEnrolled() }
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.CANCELLED))
    unlock.refresh()
    assertFalse(unlock.unlock(activity))
    assertEquals(BiometricUnlockState.Locked(), unlock.state.value)
  }

  @Test
  fun `unlock failed outcome sets a retry error`() = runTest {
    val store = FakeVaultStore().apply { seedEnrolled() }
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.FAILED))
    unlock.refresh()
    assertFalse(unlock.unlock(activity))
    val locked = unlock.state.value as BiometricUnlockState.Locked
    assertNotNull(locked.errorMessage)
  }

  @Test
  fun `unlock with a permanently invalidated key stays locked and clears the dead seal`() =
    runTest {
    val store = FakeVaultStore().apply {
      seedEnrolled()
      throwInvalidatedOnDecrypt = true
    }
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    unlock.refresh()
    assertFalse(unlock.unlock(activity))
    val locked = unlock.state.value as BiometricUnlockState.Locked
    assertTrue(locked.errorMessage!!.contains("fingerprint changed"))
    // The dead seal is deleted so re-enrolment can create a fresh key.
    assertNull(store.payload)
  }

  @Test
  fun `unlock with a tampered payload fails closed`() = runTest {
    val store = FakeVaultStore().apply { seedEnrolled() }
    val tampered = store.payload!!.copyOf()
    tampered[tampered.size - 1] = (tampered[tampered.size - 1].toInt() xor 1).toByte()
    store.payload = tampered
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    unlock.refresh()
    assertFalse(unlock.unlock(activity))
    assertTrue(unlock.state.value is BiometricUnlockState.Locked)
  }

  @Test
  fun `unlock without a vault disables the gate`() = runTest {
    val unlock = controller(FakeVaultStore(), FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertFalse(unlock.unlock(activity))
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
  }

  @Test
  fun `disable happy path clears the vault and disables`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertTrue(unlock.enroll(activity))
    assertTrue(unlock.disable(activity))
    assertNull(store.payload)
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
  }

  @Test
  fun `disable cancelled keeps the vault and the unlocked gate`() = runTest {
    val store = FakeVaultStore()
    val prompter = FakePrompter(BiometricPromptOutcome.AUTHENTICATED)
    val unlock = controller(store, prompter)
    assertTrue(unlock.enroll(activity))
    prompter.outcome = BiometricPromptOutcome.CANCELLED
    assertFalse(unlock.disable(activity))
    assertNotNull(store.payload)
    assertEquals(BiometricUnlockState.Unlocked, unlock.state.value)
  }

  @Test
  fun `explicit sign out clears the vault and disables the gate`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertTrue(unlock.enroll(activity))
    unlock.onSessionSignedOut(explicit = true)
    assertNull(store.payload)
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
  }

  @Test
  fun `session expiry keeps the vault and locks the gate`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertTrue(unlock.enroll(activity))
    unlock.onSessionSignedOut(explicit = false)
    assertNotNull(store.payload)
    assertEquals(BiometricUnlockState.Locked(), unlock.state.value)
  }

  @Test
  fun `password fallback request is consumed exactly once`() {
    val unlock = controller(FakeVaultStore(), FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertFalse(unlock.consumePasswordFallbackRequest())
    unlock.onPasswordFallbackRequested()
    assertTrue(unlock.consumePasswordFallbackRequest())
    assertFalse(unlock.consumePasswordFallbackRequest())
  }

  @Test
  fun `credential sign in unlocks the gate when enrolled`() = runTest {
    val store = FakeVaultStore().apply { seedEnrolled() }
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    unlock.refresh()
    assertEquals(BiometricUnlockState.Locked(), unlock.state.value)
    unlock.onCredentialSignIn()
    assertEquals(BiometricUnlockState.Unlocked, unlock.state.value)
  }

  @Test
  fun `credential sign in without enrolment stays disabled`() = runTest {
    val unlock = controller(FakeVaultStore(), FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    unlock.onCredentialSignIn()
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
  }

  @Test
  fun `relock locks an unlocked gate with the given message`() = runTest {
    val store = FakeVaultStore()
    val unlock = controller(store, FakePrompter(BiometricPromptOutcome.AUTHENTICATED))
    assertTrue(unlock.enroll(activity))
    unlock.relock("Session expire ho gaya hai. Password se login karo.")
    val locked = unlock.state.value as BiometricUnlockState.Locked
    assertEquals("Session expire ho gaya hai. Password se login karo.", locked.errorMessage)
    assertNotNull(store.payload)
  }

  @Test
  fun `clear enrollment wipes the vault without prompting`() = runTest {
    val store = FakeVaultStore()
    val prompter = FakePrompter(BiometricPromptOutcome.AUTHENTICATED)
    val unlock = controller(store, prompter)
    assertTrue(unlock.enroll(activity))
    val cipherCallsAfterEnroll = prompter.cipherCalls
    unlock.clearEnrollment()
    assertNull(store.payload)
    assertEquals(BiometricUnlockState.Disabled, unlock.state.value)
    assertEquals(cipherCallsAfterEnroll, prompter.cipherCalls)
  }

  @Test
  fun `availability codes map to the device capability enum`() {
    assertEquals(
      BiometricAvailability.AVAILABLE,
      biometricAvailabilityFromManagerCode(BiometricManager.BIOMETRIC_SUCCESS),
    )
    assertEquals(
      BiometricAvailability.NO_HARDWARE,
      biometricAvailabilityFromManagerCode(BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE),
    )
    assertEquals(
      BiometricAvailability.NONE_ENROLLED,
      biometricAvailabilityFromManagerCode(BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED),
    )
    assertEquals(
      BiometricAvailability.UNAVAILABLE,
      biometricAvailabilityFromManagerCode(999),
    )
  }
}
