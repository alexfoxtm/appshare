package sill.protocol

/** Fixed messages scoped to the current grant. Never display or copy strings from the packet. */
data class SessionCheck(
    val scope: String,
    val request: String?,
    val inputNotice: String? = null,
    val microphoneResult: String? = null,
) {
    companion object {
        fun parse(payload: ByteArray): SessionCheck? {
            if (payload.size > 256) return null
            val body = Json.parseObject(payload) ?: return null
            val scope = (body["scope"] as? String)?.takeIf(ScopedField::validToken) ?: return null
            val request = body["request"] as? String
            val code = body["code"]
            val notice = when (code) {
                "tapUnconfirmed" -> "The Mac couldn’t confirm that tap. Try another control in the shared window."
                "tapBlocked" -> "The Mac couldn’t reach that point. Check whether anything is covering the shared window."
                "windowNotReady" -> "Wait for the shared window to finish changing, then try again."
                "keyUnconfirmed" -> "The Mac couldn’t confirm the key. Tap an editable field in the shared window and try again."
                else -> null
            }
            if (notice != null) {
                if (body["request"] != null) return null
                return SessionCheck(scope, null, inputNotice = notice)
            }
            if (request == null || !ScopedField.validToken(request)) return null
            val microphone = when (code) {
                "micOff" -> "Microphone sharing is off for this window."
                "micWaiting" -> "No recent microphone audio reached the Mac. Check the shared app’s input, then speak and check again."
                "micReceived" -> "Recent microphone audio reached the Mac."
                else -> return null
            }
            return SessionCheck(scope, request, microphoneResult = microphone)
        }
    }
}
