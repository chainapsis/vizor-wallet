package com.keplr.vizor

import android.net.Uri
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], manifest = Config.NONE)
class IncomingUriTest {
    @Test fun acceptsVotingOnlyOnTheDedicatedCustomRoute() {
        fun accepts(raw: String) = MainActivity.acceptsIncomingUri(Uri.parse(raw))

        assertTrue(accepts("vizor://voting/open#v1=abc_-"))
        assertTrue(accepts("https://${BuildConfig.VIZOR_DEEPLINK_HOST}/voting/open#v1=abc"))
        assertTrue(accepts("zcash:u1recipient?amount=1"))
        for (raw in listOf(
            "vizor://wallet-link/v1?id=abc",
            "vizor://payment-links/open#v1=abc",
            "vizor://user@voting/open#v1=abc",
            "vizor://voting:42/open#v1=abc",
            "vizor://voting/open?extra=1#v1=abc",
            "vizor://voting/open/#v1=abc",
            "vizor://voting/%6fpen#v1=abc",
        )) assertFalse(accepts(raw))
    }
}
