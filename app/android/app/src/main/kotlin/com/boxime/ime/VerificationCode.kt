package com.boxime.ime

import java.text.Normalizer

internal object VerificationCode {
    const val TTL_MS = 180_000L

    private val invisible = Regex("""[\p{Cf}]""")
    private val source = Regex("""[【\[]([^】\]\r\n]{1,24})[】\]]""")
    private val keyword = Regex(
        """验证码|驗證碼|校验码|校驗碼|动态(?:口令|密码|码)|一次性(?:口令|密码|验证码)|""" +
            """确认码|认证码|登录码|登陆码|授权码|安全码|口令|驗証碼|動態密碼|認證碼|登入碼|""" +
            """\b(?:otp|passcode|one[- ]?time(?:\s+(?:password|passcode|code|pin|otp))?|""" +
            """(?:verification|verify|login|sign[- ]?in|security|authentication|confirmation|validation)\s+(?:code|pin|otp)|verification|verify|code)\b""",
        RegexOption.IGNORE_CASE,
    )
    private val token = Regex(
        """(?<![a-zA-Z0-9])(?:[0-9]{3}[- ]?[0-9]{3}|[0-9]{2}(?: [0-9]{2}){1,3}|[0-9](?: [0-9]){3,7}|[a-zA-Z0-9]{4,8})(?![a-zA-Z0-9])"""
    )
    private val connector = Regex(
        """[\s\p{P}是为為您你的本次登录注册操作验证输入請请使用如下号碼码]+|is|your|the|for|use|as""",
        RegexOption.IGNORE_CASE,
    )
    private val unrelatedCode = Regex("""(?:zip|postal|area|promo|error|order|booking|discount|product)\s*$""", RegexOption.IGNORE_CASE)
    private val nonCodePrefix = Regex("""(?:尾号|订单号?|金额|客服|电话|热线|卡号|工号|交易|编号|有效期|元|拨打)\s*[:：]?\s*$""")
    private val nonCodeSuffix = Regex("""^\s*(?:元|秒|分钟|年|月|小时|天|次|[./-][0-9])""")

    // A missing service-centre timestamp is common on some dual-SIM devices.
    fun remainingMs(sentAtMs: Long, now: Long): Long =
        if (sentAtMs <= 0 || sentAtMs > now) TTL_MS else (TTL_MS - (now - sentAtMs)).coerceAtLeast(0)

    fun extract(body: String, fallbackSender: String = ""): Pair<String, String>? {
        val text = Normalizer.normalize(body.take(4096), Normalizer.Form.NFKC)
            .replace(invisible, "")
        val markers = keyword.findAll(text).filterNot {
            it.value.equals("code", ignoreCase = true) &&
                unrelatedCode.containsMatchIn(text.substring((it.range.first - 16).coerceAtLeast(0), it.range.first))
        }.toList()
        if (markers.isEmpty()) return null
        var best: String? = null
        var bestScore = Int.MIN_VALUE
        for (match in token.findAll(text)) {
            val code = match.value.filter { it.isLetterOrDigit() }
            if (code.none { it.isDigit() }) continue
            val start = match.range.first
            val end = match.range.last + 1
            val before = text.substring((start - 12).coerceAtLeast(0), start)
            val after = text.substring(end, (end + 12).coerceAtMost(text.length))
            if (nonCodePrefix.containsMatchIn(before) || nonCodeSuffix.containsMatchIn(after)) continue
            if (before.length >= 2 && before.last() in "./-" && before[before.length - 2].isDigit()) continue
            for (marker in markers) {
                val follows = marker.range.last < start
                val from = if (follows) marker.range.last + 1 else end
                val to = if (follows) start else marker.range.first
                if (to - from !in 0..32) continue
                val gap = text.substring(from, to)
                if (gap.any { it.isDigit() } || gap.contains('。') || gap.contains(". ")) continue
                val direct = gap.replace(connector, "").isEmpty()
                val generic = marker.value.equals("code", ignoreCase = true)
                // An unrelated number in a warning, receipt or signature is not a fallback.
                if (!direct && (generic || gap.length > 20 || gap.contains(';') ||
                        gap.contains(',') || gap.contains("【") || gap.contains("】"))) continue
                val score = (if (direct) 80 else 0) + (if (follows) 10 else 0) +
                    (if (generic) 0 else 15) - gap.length
                if (score > bestScore) {
                    best = code
                    bestScore = score
                }
            }
        }
        val code = best ?: return null
        val label = source.findAll(text).map { it.groupValues[1].trim() }
            .firstOrNull { it.isNotBlank() && it != code && !keyword.containsMatchIn(it) }
            ?: fallbackSender.take(12).ifBlank { "短信" }
        return code to label
    }
}
