package com.boxime.ime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class VerificationCodeTest {
    @Test fun recognizesCommonFormatsAndChoosesTheNearbyCode() {
        for ((sms, expected) in listOf(
            "【测试】尾号1234的用户，您的短信验证码为：０５６７８９，5分钟内有效" to "056789",
            "登录口令是 0023，请勿泄露" to "0023",
            "動態驗證碼【３２１４】" to "3214",
            "【服务】您的一次性密码为 381-640" to "381640",
            "【快递】您的登录码：2 5 4 0 0 6" to "254006",
            "883 620 is your Example verification code. Do not share it." to "883620",
            "Your security code is A49zP3" to "A49zP3",
            "Use 242308 as your one-time password" to "242308",
            "您的动态密码 123\u200b658，交易金额2000元" to "123658",
            "【公司】您的验证码是 03452319 。客服电话 12345" to "03452319",
            "Code: 972465" to "972465",
            "G-042613 is your Google verification code." to "042613",
            "【测试】订单号 897356，验证码：0265，请勿泄露" to "0265",
        )) {
            assertEquals(sms, expected, VerificationCode.extract(sms)?.first)
        }
        assertEquals("示例", VerificationCode.extract("[示例] 验证码 1234")?.second)
    }

    @Test fun rejectsUnrelatedNumbersAndLongNumericPrefixes() {
        for (sms in listOf(
            "【服务】订单号 489123，请查看",
            "请勿向他人提供验证码。客服 12345",
            "验证码已失效，请重新获取",
            "验证码为13800138000", "验证码 123456789", "验证码 123", "验证码为2026-12-30",
            "尾号5678，交易金额3500元，切勿泄露验证码",
            "Your verification code expired. Call 800-555-1234.",
            "Your zip code is 10001", "Error code 4001", "Login on device 932149",
        )) assertNull(sms, VerificationCode.extract(sms))
    }

    @Test fun delayedBroadcastsDoNotRenewExpiredCodes() {
        assertEquals(0L, VerificationCode.remainingMs(1000L, 181000L))
        assertEquals(1000L, VerificationCode.remainingMs(1000L, 180000L))
        assertEquals(180000L, VerificationCode.remainingMs(0L, 180000L))
    }
}
