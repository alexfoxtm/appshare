package sill.android

import android.app.Activity
import android.app.Dialog
import android.graphics.Typeface
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.util.TypedValue
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import sill.protocol.DesignTokens
import java.util.concurrent.Executor

/**
 * The phone's own sheet. "Use Mac Password" declines and does not type anything.
 * The fingerprint prompt is the system one. Its negative button declines.
 * MainActivity presents this sheet through SessionSheet when a sudo challenge arrives.
 */
class ApprovalSheet(private val activity: Activity) {
    fun show(
        comparison: String,
        challenge: ByteArray,
        macID: String,
        executor: Executor,
        onApprove: (ByteArray) -> Unit,
        onDecline: () -> Unit,
    ) {
        val density = activity.resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(DesignTokens.Neutral.CANVAS)
            setPadding(dp(DesignTokens.Space.XL_DP), dp(DesignTokens.Space.XL_DP), dp(DesignTokens.Space.XL_DP), dp(DesignTokens.Space.XL_DP))
        }
        root.addView(TextView(activity).apply {
            text = "Approve sudo"
            setTextColor(DesignTokens.Neutral.TEXT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.DEFAULT_BOLD
        })
        root.addView(TextView(activity).apply {
            text = comparison
            setTextColor(DesignTokens.Neutral.TEXT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 32f)
            letterSpacing = 0.2f
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, dp(DesignTokens.Space.LG_DP), 0, dp(DesignTokens.Space.SM_DP))
        })
        root.addView(TextView(activity).apply {
            text = "Match this code on the Mac. AppShare does not type the Mac password."
            setTextColor(DesignTokens.Neutral.SUPPORTING)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        })
        val dialog = Dialog(activity)
        val approve = Button(activity).apply {
            text = "Approve with fingerprint"
            setTextColor(DesignTokens.Neutral.ON_ACTION)
            setBackgroundColor(DesignTokens.Neutral.ACTION)
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            setOnClickListener { fingerprint(dialog, challenge, macID, executor, onApprove, onDecline) }
        }
        val decline = Button(activity).apply {
            text = "Use Mac Password"
            setTextColor(DesignTokens.Neutral.TEXT)
            setBackgroundColor(DesignTokens.Neutral.CONTROL)
            minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            setOnClickListener {
                dialog.dismiss()
                onDecline()
            }
        }
        val gap = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT)
        gap.topMargin = dp(DesignTokens.Space.MD_DP)
        root.addView(approve, gap)
        root.addView(decline, LinearLayout.LayoutParams(gap))
        dialog.setContentView(root)
        dialog.setCancelable(true)
        dialog.setOnCancelListener { onDecline() }
        dialog.show()
    }

    private fun fingerprint(
        dialog: Dialog,
        challenge: ByteArray,
        macID: String,
        executor: Executor,
        onApprove: (ByteArray) -> Unit,
        onDecline: () -> Unit,
    ) {
        val signature = ApprovalKey.signature(macID) ?: run {
            dialog.dismiss()
            onDecline()
            return
        }
        var settled = false
        fun settle(approved: ByteArray?) {
            if (settled) return
            settled = true
            dialog.dismiss()
            if (approved == null) onDecline() else onApprove(approved)
        }
        val prompt = BiometricPrompt.Builder(activity)
            .setTitle("Approve sudo")
            .setSubtitle("Fingerprint")
            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .setNegativeButton("Use Mac Password", executor) { _, _ -> settle(null) }
            .build()
        prompt.authenticate(
            BiometricPrompt.CryptoObject(signature),
            CancellationSignal(),
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    val crypto = result.cryptoObject?.signature
                    if (crypto == null) {
                        settle(null)
                        return
                    }
                    try {
                        crypto.update(challenge)
                        settle(crypto.sign())
                    } catch (_: java.security.SignatureException) {
                        settle(null)
                    } catch (_: java.security.KeyStoreException) {
                        settle(null)
                    } catch (_: android.security.KeyStoreException) {
                        settle(null)
                    }
                }
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    settle(null)
                }
            },
        )
    }
}
