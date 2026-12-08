package sill.android

import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.util.TypedValue
import android.view.Gravity
import android.view.View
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
        fun add(view: View) {
            val params = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            )
            if (root.childCount > 0) params.topMargin = dp(DesignTokens.Space.LG_DP)
            root.addView(view, params)
        }
        add(TextView(activity).apply {
            text = "Approve sudo"
            setTextColor(DesignTokens.Neutral.TEXT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.create(Typeface.DEFAULT, 600, false)
        })
        add(TextView(activity).apply {
            text = comparison
            setTextColor(DesignTokens.Neutral.TEXT)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 32f)
            typeface = Typeface.MONOSPACE
            letterSpacing = 0f
            gravity = Gravity.CENTER_HORIZONTAL
            textAlignment = View.TEXT_ALIGNMENT_CENTER
        })
        add(TextView(activity).apply {
            text = "Match this code on the Mac. AppShare does not type the Mac password."
            setTextColor(DesignTokens.Neutral.SUPPORTING)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
        })
        val dialog = Dialog(activity)
        fun button(label: String, fill: Int, ink: Int, stroke: Int, onClick: () -> Unit) =
            Button(activity, null, android.R.attr.borderlessButtonStyle).apply {
                text = label
                isAllCaps = false
                stateListAnimator = null
                setTextColor(ink)
                backgroundTintList = null
                background = GradientDrawable().apply {
                    setColor(fill)
                    cornerRadius = dp(DesignTokens.Layout.CONTROL_RADIUS_DP).toFloat()
                    if (stroke != 0) setStroke(dp(DesignTokens.Layout.HAIRLINE_DP).coerceAtLeast(1), stroke)
                }
                minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
                setOnClickListener { onClick() }
            }
        add(button("Approve with fingerprint", DesignTokens.Neutral.ACTION, DesignTokens.Neutral.ON_ACTION, 0) {
            fingerprint(dialog, challenge, macID, executor, onApprove, onDecline)
        })
        add(button("Use Mac Password", Color.TRANSPARENT, DesignTokens.Neutral.TEXT, DesignTokens.Neutral.DIVIDER) {
            dialog.dismiss()
            onDecline()
        })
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
