package app.lociate.android.ui.screen.paywall

import android.content.res.Resources
import app.lociate.android.R
import app.lociate.android.domain.model.BillingPeriod
import app.lociate.android.domain.model.IntroPrice
import app.lociate.android.domain.model.PeriodUnit
import app.lociate.android.domain.model.PlanOffer

/** "$4.99 per month", or the bare price of a one-time purchase. */
internal fun PlanOffer.priceText(resources: Resources): String =
    period?.let { resources.pricePer(price, it) } ?: price

/** What happens before [priceText] applies: a trial, a lower first price, or both. */
internal fun PlanOffer.termsText(resources: Resources): String? {
    val recurring = priceText(resources)
    val trial = freeTrial?.let { resources.duration(it) }
    val first = intro?.let { resources.introText(it) }
    return when {
        trial != null && first != null ->
            resources.getString(R.string.paywall_terms_trial_intro, trial, first, recurring)
        trial != null -> resources.getString(R.string.paywall_terms_trial, trial, recurring)
        first != null -> resources.getString(R.string.paywall_terms_intro, first, recurring)
        period == null -> resources.getString(R.string.paywall_terms_once)
        else -> null
    }
}

internal val PlanOffer.buttonLabel: Int
    get() = when {
        freeTrial != null -> R.string.paywall_start_trial
        period == null -> R.string.paywall_buy
        else -> R.string.paywall_subscribe
    }

/** "$0.99 for 1 month", "$0.99 per month for 3 months". */
private fun Resources.introText(intro: IntroPrice): String {
    val total = intro.period.copy(count = intro.period.count * intro.cycles)
    val price = if (intro.cycles > 1) pricePer(intro.price, intro.period) else intro.price
    return getString(R.string.paywall_intro_for, price, duration(total))
}

private fun Resources.pricePer(price: String, period: BillingPeriod): String {
    if (period.count != 1) {
        return getString(R.string.paywall_price_every, price, duration(period))
    }
    val format = when (period.unit) {
        PeriodUnit.DAY -> R.string.paywall_price_per_day
        PeriodUnit.WEEK -> R.string.paywall_price_per_week
        PeriodUnit.MONTH -> R.string.paywall_price_per_month
        PeriodUnit.YEAR -> R.string.paywall_price_per_year
    }
    return getString(format, price)
}

private fun Resources.duration(period: BillingPeriod): String {
    val plural = when (period.unit) {
        PeriodUnit.DAY -> R.plurals.duration_days
        PeriodUnit.WEEK -> R.plurals.duration_weeks
        PeriodUnit.MONTH -> R.plurals.duration_months
        PeriodUnit.YEAR -> R.plurals.duration_years
    }
    return getQuantityString(plural, period.count, period.count)
}
