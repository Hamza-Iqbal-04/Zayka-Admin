Qore Management Suite - Premium UI Design System

This document outlines the standard UI patterns, variables, and structural rules used to achieve the clean, "floating" premium SaaS aesthetic across the Qore admin dashboard.

Use this guide when refactoring remaining screens (Orders, Inventory, Analytics, POS, etc.) to ensure a 100% cohesive, professional look.

1. The Core Principle: The "Floating" Canvas

The most important rule of this design system is that individual screens must not have their own solid grey or white backgrounds.

The MainScreen.dart wrapper already provides the overarching Canvas (a soft grey in light mode, or a deep tint in dark mode). The inner screens must sit on a Colors.transparent Scaffold so the unified background shows through, allowing the inner panels to "float".

Rule: Always set your Scaffold background to transparent:

Scaffold(
backgroundColor: Colors.transparent, // ✅ Do this
// backgroundColor: Theme.of(context).scaffoldBackgroundColor, // ❌ DO NOT DO THIS
body: ...
)

2. Core UI Variables (Copy & Paste Setup)

Every structural container (Lists, Detail Panes, Maps, Chart Sections) must use these exact variables to maintain the same depth, border softness, and color contrast.

Place this at the top of your build method (or inside the widget where Theme.of(context) is accessible):

final theme = Theme.of(context);
final isDark = theme.brightness == Brightness.dark;
final primary = theme.colorScheme.primary;

// 1. Card Background: Pure white (light) or tinted dark (dark)
final Color cardBg = isDark
? const Color(0xFF1D1B26).withOpacity(0.85)
: Colors.white;

// 2. Soft Glass Border: Invisible almost, just enough to separate
final Color glassBorder = isDark
? const Color(0xFF4A4452).withOpacity(0.15)
: Colors.black.withOpacity(0.06);

// 3. Deep Premium Shadow: High blur, negative spread for a "floating" effect
final List<BoxShadow> premiumShadow = [
BoxShadow(
color: isDark
? const Color(0xFF4A148C).withOpacity(0.15)
: Colors.black.withOpacity(0.06),
blurRadius: 32,
spreadRadius: -4,
offset: const Offset(0, 12),
)
];

3. Structural Containers & Panels

Whenever you create a main section on the screen (e.g., an Order List, a Graph Box, a Form Pane), wrap it in this exact container.

Rules:

Outer Radius: Strictly 24px.

Padding: 24px or 20px internally. Never cram text against the edges.

Shadow: Must use premiumShadow.

Container(
padding: const EdgeInsets.all(24),
decoration: BoxDecoration(
color: cardBg,
borderRadius: BorderRadius.circular(24), // 👈 Strict 24px outer radius
border: Border.all(color: glassBorder, width: 1),
boxShadow: premiumShadow,
),
clipBehavior: Clip.antiAlias, // Important if contents bleed over rounded corners
child: ...
)

4. KPI & Metric Cards

KPI cards must be clean, highly legible, and devoid of muddy gradients or heavy colors.

Rules for KPI Cards:

Background: Pure cardBg (White or dark). NO gradients.

Shadow: Use premiumShadow.

Border: Combine glassBorder with a slight hint of the card's specific status color.

Icons: Use an accentColor.withOpacity(0.1) background with 12px border radius.

Values: Use FontWeight.w900 and letterSpacing: -1.0 for massive, clean numbers.

Example Border snippet for a KPI card:

border: Border.all(
color: isDark
? const Color(0xFF4A4452).withOpacity(0.15)
: statusColor.withOpacity(0.15), // 👈 Hint of color based on status (red/green/blue)
width: 1,
),

5. Inner Elements (Lists, Rows, Form Fields)

Items inside the main structural containers need to be clearly separated without adding visual clutter. Do not use shadows inside already shadowed containers.

Rules for Inner Items:

Background Contrast: Use a very subtle contrast color, NOT a heavy grey.

Light mode inner box: Color(0xFFF9FAFB)

Dark mode inner box: Color(0xFF13111C)

Borders: Use glassBorder.

Corner Radius: Use 16px or 12px for inner list items (so it looks nicely nested inside the 24px outer container).

Shadows: None.

Example Inner List Item:

Container(
padding: const EdgeInsets.all(16),
decoration: BoxDecoration(
color: isDark ? const Color(0xFF13111C) : const Color(0xFFF9FAFB),
borderRadius: BorderRadius.circular(16),
border: Border.all(color: glassBorder),
),
child: ... // Row data
)

6. Form Inputs & Search Bars

Forms should look like modern Stripe/Apple inputs. No thick black borders.

Rules:

Radius: 12px to 16px.

Fill Color: Same as inner elements (0xFFF9FAFB or 0xFF13111C).

Focused Border: Use Theme.of(context).primaryColor with width: 2.

Dense: Use isDense: true and contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14).

InputDecoration(
hintText: 'Search...',
filled: true,
fillColor: isDark ? Colors.white.withOpacity(0.05) : const Color(0xFFF9FAFB),
contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
border: OutlineInputBorder(
borderRadius: BorderRadius.circular(16),
borderSide: BorderSide.none, // Hide default border
),
focusedBorder: OutlineInputBorder(
borderRadius: BorderRadius.circular(16),
borderSide: BorderSide(color: primaryColor, width: 2),
),
)

7. Layout & Spacing Rules

Outer Margins: Keep 24px to 32px padding around the very edge of the scrollable content.

Gaps between Main Panels: Use SizedBox(height: 24) or 32 vertically.

Gaps between Inner Items: Use SizedBox(height: 12) or 16.

Complex layouts (Charts + Lists): Do not cram them side-by-side if space is tight. Stack them vertically or use Row with flexible Expanded widgets.

8. Typography Hierarchy

Use standard Material typography but override the weights for a premium feel:

Page Titles: fontSize: 28 or 30, fontWeight: FontWeight.w900, letterSpacing: -0.5.

Section Headers: fontSize: 18, fontWeight: FontWeight.bold.

KPI Values: fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: -1.0.

Small Labels/Tags: fontSize: 10 or 11, fontWeight: FontWeight.w800, letterSpacing: 0.5, toUpperCase().

9. Refactoring Checklist for Remaining Screens

When you open a screen (like InventoryScreenLarge.dart, OrdersScreenLarge.dart, or AnalyticsScreen.dart), follow these steps exactly:

[ ] 1. Transparent Scaffold: Find Scaffold(backgroundColor: ...) and change it to Colors.transparent.

[ ] 2. Inject Variables: Paste the cardBg, glassBorder, and premiumShadow variables at the top of the build method.

[ ] 3. Upgrade Main Containers: Find all main Containers or Cards. Change their borderRadius to 24, set their color to cardBg, set border to glassBorder, and apply premiumShadow.

[ ] 4. Clean Inner Lists: Find ListView items. Remove any elevation or shadows. Set their borderRadius to 16, and background color to Color(0xFFF9FAFB) (light) or Color(0xFF13111C) (dark).

[ ] 5. Fix KPI Cards: Ensure all Metric/KPI cards are clean white/dark boxes. Remove linear gradients. Ensure the shadow is premiumShadow. Give the border a hint of the KPI's accent color.

[ ] 6. Clean Inputs/Dropdowns: Remove muddy grey Colors.grey[200] backgrounds from search bars and dropdowns. Use the clean 0xFFF9FAFB fallback with soft 16px rounded corners.

[ ] 7. Verify Spacing: Ensure there is at least 24px of padding between major sections so the UI can "breathe".
