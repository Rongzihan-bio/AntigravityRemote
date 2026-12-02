# Antigravity visual system

The 0.4 visual refresh retains 0.3.2 navigation, session actions and state transitions.

- Canvas: light `#F7F7F8`, dark `#0D0E11`; surface: `#FFFFFF` / `#16181D`.
- Hairlines: black 6% / white 8%. Primary actions: `#111111` / `#F5F5F5`, with inverse text.
- Semantic colors use separate light/dark values; every state also has a label or symbol.
- SF Pro for reading and controls, SF Mono for devices, models, paths, versions, time and code. All content fonts scale with Dynamic Type.
- Spacing rhythm: 4 / 8 / 12 / 16 / 20 / 24 / 32 pt. Card radius 18, input dock 26, controls at least 44 pt.
- Navigation and input surfaces use ultra-thin material; custom glass surfaces become opaque when Reduce Transparency is enabled.
- Status breathing is reserved for running tasks. Interaction transitions respect Reduce Motion. No decorative continuous animation.
- Home: compact context pills → search → generously spaced conversation cards. Chat: readable text → terminal details → floating composer. Only approvals and uncertain outcomes use prominent amber outlines.
- Empty states give a next action; errors remain dismissible. No fabricated account identity or online status.

Implementation source of truth: `AntigravityRemote/Design/DesignTokens.swift` and `Components.swift`.
