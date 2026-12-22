package app.lociate.android.domain.model

/** What Lociate sells. The ids are shared with iOS, RevenueCat and Google Play. */
enum class SubscriptionPlan(val productId: String, val tier: SubscriptionTier) {
    PREMIUM_MONTHLY("premium_monthly", SubscriptionTier.PREMIUM),
    PREMIUM_YEARLY("premium_yearly", SubscriptionTier.PREMIUM),
    FAMILY_MONTHLY("family_monthly", SubscriptionTier.FAMILY),
    FAMILY_YEARLY("family_yearly", SubscriptionTier.FAMILY),
    LIFETIME_INDIVIDUAL("lifetime_individual", SubscriptionTier.PREMIUM),
    LIFETIME_FAMILY("lifetime_family", SubscriptionTier.FAMILY);

    val isLifetime: Boolean get() = this == LIFETIME_INDIVIDUAL || this == LIFETIME_FAMILY

    companion object {
        /** Google adds the base plan to a subscription's id: `premium_monthly:monthly`. */
        fun fromProductId(id: String): SubscriptionPlan? =
            entries.find { it.productId == id.substringBefore(':') }
    }
}

enum class PeriodUnit { DAY, WEEK, MONTH, YEAR }

data class BillingPeriod(val count: Int, val unit: PeriodUnit)

/** A plan as Google Play sells it to this user. Every price comes from the store. */
data class PlanOffer(
    val plan: SubscriptionPlan,
    /** What is charged once any trial or introductory price has ended. */
    val price: String,
    /** How often [price] is charged. Null for a one-time purchase. */
    val period: BillingPeriod?,
    /** Length of the free trial this user would get, if any. */
    val freeTrial: BillingPeriod? = null,
    val intro: IntroPrice? = null
)

/** A lower price for the first [cycles] periods. */
data class IntroPrice(val price: String, val period: BillingPeriod, val cycles: Int)
