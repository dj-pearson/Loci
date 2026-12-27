package app.lociate.android.domain.model

import androidx.annotation.StringRes
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Dining
import androidx.compose.material.icons.filled.DirectionsCar
import androidx.compose.material.icons.filled.Explore
import androidx.compose.material.icons.filled.FitnessCenter
import androidx.compose.material.icons.filled.Forest
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.Lightbulb
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.ShoppingCart
import androidx.compose.material.icons.filled.Warning
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import app.lociate.android.R

/**
 * What a note is about. The enum name is what the database and the server store, so it never
 * changes; [label] is what the user reads.
 *
 * @property color on light surfaces, and under a white symbol.
 * @property nightColor the same hue for dark surfaces, and under a dark symbol.
 */
enum class LocusCategory(
    @StringRes val label: Int,
    val icon: ImageVector,
    val color: Color,
    val nightColor: Color
) {
    GENERAL(R.string.category_general, Icons.Default.LocationOn, Color(0xFF2563EB), Color(0xFF7AA2FF)),
    FOOD(R.string.category_food, Icons.Default.Dining, Color(0xFFAD4A0A), Color(0xFFF2AE72)),
    SHOPPING(R.string.category_shopping, Icons.Default.ShoppingCart, Color(0xFFB4235F), Color(0xFFF59CC0)),
    PARKING(R.string.category_parking, Icons.Default.DirectionsCar, Color(0xFF475A75), Color(0xFFAAB8CF)),
    HEALTH(R.string.category_health, Icons.Default.FitnessCenter, Color(0xFF127A46), Color(0xFF74D3A0)),
    TRAVEL(R.string.category_travel, Icons.Default.Explore, Color(0xFF0B7285), Color(0xFF6FCFE0)),
    TIP(R.string.category_tip, Icons.Default.Lightbulb, Color(0xFF856000), Color(0xFFE6CB62)),
    WARNING(R.string.category_warning, Icons.Default.Warning, Color(0xFFBF3A12), Color(0xFFFF9A73)),
    HOME(R.string.category_home, Icons.Default.Home, Color(0xFF7A4B31), Color(0xFFD8AD93)),
    OUTDOOR(R.string.category_outdoor, Icons.Default.Forest, Color(0xFF4B6B16), Color(0xFFB4D277));

    companion object {
        fun fromString(value: String): LocusCategory {
            return entries.find { it.name.equals(value, ignoreCase = true) } ?: GENERAL
        }
    }
}
