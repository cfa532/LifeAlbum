package uk.inoku.lifedrive.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

// Material type roles sized after the iOS Dynamic Type styles the iOS screens
// use, with Material's added letter spacing removed. Screens pick a role here
// instead of overriding font sizes: an overridden size keeps the role's line
// height, which is how grid captions ended up taller than on iOS.
private fun style(size: Int, line: Int, weight: FontWeight = FontWeight.Normal) =
    TextStyle(fontSize = size.sp, lineHeight = line.sp, fontWeight = weight, letterSpacing = 0.sp)

val LifeDriveTypography = Typography(
    displayLarge = style(34, 41, FontWeight.Bold),      // largeTitle
    displayMedium = style(34, 41, FontWeight.Bold),
    displaySmall = style(28, 34, FontWeight.Bold),      // title1
    headlineLarge = style(28, 34, FontWeight.SemiBold),
    headlineMedium = style(24, 30, FontWeight.SemiBold),
    headlineSmall = style(22, 28, FontWeight.SemiBold), // title2
    titleLarge = style(20, 25, FontWeight.SemiBold),    // title3
    titleMedium = style(17, 22, FontWeight.SemiBold),   // headline
    titleSmall = style(15, 20, FontWeight.SemiBold),
    bodyLarge = style(17, 22),                          // body
    bodyMedium = style(15, 20),                         // subheadline
    bodySmall = style(13, 18),                          // footnote
    labelLarge = style(15, 20, FontWeight.Medium),      // buttons
    labelMedium = style(12, 16),                        // caption
    labelSmall = style(11, 13),                         // caption2
)
