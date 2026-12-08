package com.nostrvault.ui.screens.shareportal

import com.nostrvault.service.NWCNoPreimageException
import com.nostrvault.service.NWCNotSentException
import com.nostrvault.service.NWCTimeoutException
import com.nostrvault.service.NWCWalletException
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Which pay failures lock the review card's Pay button (a second tap could pay twice). */
class PayReviewMayStillPayTest {
    @Test
    fun noReplyOrNoProofLocksPay() {
        assertTrue(PayReviewViewModel.mayStillSettle(NWCTimeoutException()))
        assertTrue(PayReviewViewModel.mayStillSettle(NWCNoPreimageException()))
    }

    @Test
    fun walletErrorLocksUnlessItRefusedBeforePaying() {
        for (code in listOf("INTERNAL", "OTHER", "PAYMENT_FAILED", "NOT_FOUND", "")) {
            assertTrue(code, PayReviewViewModel.mayStillSettle(NWCWalletException(code, "x")))
        }
        for (code in listOf("INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED", "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED")) {
            assertFalse(code, PayReviewViewModel.mayStillSettle(NWCWalletException(code, "x")))
        }
    }

    @Test
    fun notSentOrOtherErrorsLeavePayOn() {
        assertFalse(PayReviewViewModel.mayStillSettle(NWCNotSentException("not sent")))
        assertFalse(PayReviewViewModel.mayStillSettle(IllegalStateException("bad invoice")))
    }
}
