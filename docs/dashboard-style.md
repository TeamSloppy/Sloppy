---
layout: doc
title: Sloppy Visual Design
---

# Sloppy Visual Design

This is the canonical visual design reference for Sloppy, approved by the owner on **2026-10-05**. The references are the owner-approved HTML presentation, stored separately from the repository, and the two owner-supplied wordmark images below. Its design values are preserved in this document.

Use the editorial direction for websites, documentation visuals, presentations, and brand materials. It uses warm paper, deep forest backgrounds, compact bold typography, generous space, and restrained color. Follow the shared direction for the [web Dashboard](#web-dashboard-design-system) and the platform guidance below for native product interfaces.

## Approved wordmark

The wordmark is **`sloppy.`**, entirely lowercase, with a terminal period. Its dense, bold sans-serif lettering is part of the identity. Preserve the letter shapes, spacing, baseline, and period; the font is as important as the color.

### Dark version

![Approved Sloppy wordmark: paper lettering with a mint period on forest dark](/design/sloppy-wordmark-dark-reference.png)

- Background: forest dark `#20261e`.
- Lettering: warm paper `#f5f2e9`.
- Period: soft mint `#c8e2ae`.
- Keep the period on the same baseline, in the same font and weight as the lettering.

### Light version

![Approved Sloppy wordmark: ink lettering and period on warm paper](/design/sloppy-wordmark-light-reference.png)

- Background: warm paper `#f5f2e9`.
- Lettering and period: ink `#242521`.
- The monochrome period in this version is intentional.

These are the owner's supplied references, preserved without edits. Their principal RGB values match the presentation tokens. The different image dimensions are reference crops, not prescribed logo dimensions.

### Font and spacing

The presentation renders the logo as live text using this exact CSS:

```css
font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Arial, sans-serif;
font-size: 29px;
font-weight: 750;
letter-spacing: -1.2px;
```

This is a **system sans-serif wordmark**, not a separately bundled custom font. On Apple surfaces the stack requests the Apple system font, commonly SF Pro; other systems resolve the listed fallbacks. The CSS does not pin a font file or guarantee identical glyphs on every platform. Keep the approved images as the visual authority when checking the result.

Scale tracking proportionally with logo size: `-1.2 / 29`, approximately **`-0.04138em`**. Preserve weight 750 where the font supports it; static fallback fonts may select a nearby weight. Native implementations should match the reference visually rather than assume a named system weight is an exact numeric equivalent.

```html
<span class="sloppy-wordmark">sloppy<span class="sloppy-wordmark-dot">.</span></span>
```

```css
.sloppy-wordmark {
  display: inline-block;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Arial, sans-serif;
  font-size: 29px;
  font-weight: 750;
  letter-spacing: -0.04138em;
  white-space: nowrap;
  color: #242521;
}

.sloppy-wordmark-on-dark {
  color: #f5f2e9;
}

.sloppy-wordmark-on-dark .sloppy-wordmark-dot {
  color: #c8e2ae;
}
```

Use the base class on paper; add `sloppy-wordmark-on-dark` on forest. If exact cross-platform glyph reproduction is required, use artwork made from and checked against the approved reference rather than silently changing the font. The attached PNGs are documentation references with baked backgrounds, not transparent production assets.

### Logo rules

- Keep the spelling `sloppy.`; do not capitalize the wordmark or omit the period. Product names in prose may still use “Sloppy”.
- Use the approved light or dark configuration. The dark version's mint period is its only internal color accent.
- Give the logo clear space on every side. A practical minimum is half the rendered wordmark height; increase it on covers and standalone compositions.
- Scale uniformly. Do not stretch, outline, add shadows, or enclose the logo in a decorative badge.
- Do not substitute Fira Code, another monospace, a rounded font, or a decorative face.
- Check the period at small sizes. Render it as a glyph, not a separate geometric circle.

## Palette

These values were captured from the approved HTML presentation and are preserved here as the editorial palette.

| Role | Value | Use |
| --- | --- | --- |
| Warm paper | `#f5f2e9` | Main light background; text on forest |
| Forest dark | `#20261e` | Dark backgrounds and covers |
| Ink | `#242521` | Main text on paper or mint |
| Soft mint | `#c8e2ae` | Highlight backgrounds; dark wordmark period; emphasis on forest |
| Coral | `#d94e34` | Selective emphasis and occasional section backgrounds |
| Muted text on paper | `#6d7066` | Supporting text |
| Divider on paper | `#d5d7ca` | Thin separators and table rules |
| Muted text on forest | `#b5bfad` | Supporting text on dark surfaces |
| Divider on forest | `#52604a` | Thin separators on dark surfaces |
| Divider on mint | `#9bbc80` | Separators on mint backgrounds |

Paper and forest are the principal backgrounds. Mint provides a softer highlight; coral provides stronger emphasis. Use color to establish hierarchy rather than distribute every accent across every screen.

Coral is a large-text or graphical accent: coral on paper and paper on coral should not be assumed to pass normal-text contrast requirements. Use ink for normal text on light surfaces, check actual foreground/background pairs, and provide visible keyboard focus. Status meaning also needs text or an icon. The presentation does not define a complete accessible status-color system.

## Typography

Use the same system sans-serif stack for interface and editorial text. Reserve monospace for code, command output, identifiers, and technical data that benefit from aligned glyphs. Do not make the whole interface monospaced.

Headings are large and compact; body text uses a regular weight and comfortable line height. Negative tracking belongs to large headings and the wordmark, not body text.

The presentation's desktop reference canvas is **1600 × 900**. These are its verified CSS values, not fixed sizes for every app or viewport:

| Element | Size | Weight | Tracking | Line height |
| --- | --- | --- | --- | --- |
| Cover title | `112px` | `650` | `-6px` | `1.01` |
| Slide title | `62px` | `620` | `-2.9px` | `1.07` |
| Section heading | `32px` | `650` | `-0.7px` | `1.15` |
| Lead paragraph | `29px` | Regular | Normal | `1.38` |
| Body paragraph | `26px` | Regular | Normal | `1.42` |
| Supporting copy | `21px` | Regular | Normal | `1.4` |
| Footnote | `18px` | Regular | Normal | `1.45` |
| Wordmark | `29px` | `750` | `-1.2px` | Inherits local text context |

Scale editorial typography for the target canvas. In product UI, choose sizes suited to controls, content density, platform conventions, and accessibility; preserve the hierarchy rather than copying presentation pixels. On Apple platforms, keep text scaling and native interaction behavior.

## Composition

- Establish one main focal point: a heading, statement, screenshot, or comparison. Give it room.
- Use a flat canvas with clear alignment. Prefer open columns, text rows, and thin rules to decorative card grids.
- Keep generous margins and a consistent rhythm between heading, explanation, and evidence.
- Keep text groups purposeful. Avoid redundant kickers, labels, badges, and footer fragments.
- Use tables for real comparisons and numbered sequences for real steps; keep their styling quiet.
- Use genuine product screenshots when they help explain a feature. Preserve aspect ratio and identify examples accurately.
- Paper, forest, and mint backgrounds can distinguish sections. Use coral backgrounds sparingly.
- Avoid decorative gradients, glows, hard offset shadows, neon outlines, and busy backgrounds.

On its reference canvas the presentation uses `56px` top padding, `90px` horizontal padding, `80px` bottom padding, and a `36px` gap after the top line. These establish the rhythm for presentation materials; app screens use their own consistent responsive spacing.

## Product interfaces

Apply the visual system of the target surface while preserving its controls, accessibility, and layout conventions.

### Web Dashboard design system

The Dashboard is a neutral dark workspace. **Minimal** is the default theme and the reference for new settings, lists, and editor views. Use theme tokens so screens follow the user's theme and accent settings. Keep the workspace flat, with thin separators, compact headings, and clear control states.

| Role | Dashboard tokens | Minimal reference |
| --- | --- | --- |
| Canvas and panel | `--bg`, `--surface` | `#050505`, `#080808` |
| Raised and selected surfaces | `--surface-2`, `--surface-3` | `#101010`, `#1c1c1c` |
| Text and supporting text | `--text`, `--muted` | `#f5f5f5`, `#a1a1a1` |
| Separators and stronger outlines | `--line`, `--line-strong` | `#292929`, `#666666` |
| Settings fields | `--settings-control-bg`, `--settings-control-border`, `--settings-label` | `#0b0b0b`, `#393939`, `#b0b0b0` |
| Settings keyboard focus | `--settings-focus` | `#4e9bff` |
| Settings primary action | `--settings-primary-bg`, `--settings-primary-border`, `--settings-primary-text`, `--settings-primary-hover` | Light fill and border, dark text, quieter light fill on hover |
| Status | `--success`, `--warn`, `--danger` | `#7ac991`, `#d6a768`, `#f17c7c` |

Use `--font-ui` for product text and `--font-mono` for code, paths, and technical values. Use the existing Material Symbols icon family and `--control-radius` for controls. Keep the configured `--accent` for focus or selection where the shared component calls for it. Status and selection have a text label, icon, or checked state alongside color.

Build settings within `.settings-shell` and `.settings-main`. Use `.entry-editor-card` and `.entry-editor-head` for the page body and title, `.entry-form-grid` for related fields, and `.agent-tools-switch` for Boolean settings. Use the `.actor-team-search` dropdown pattern for searchable choices. Space sections with thin separators, use `.settings-primary-action` for the main save button, and place form feedback next to the affected controls or action. Put optional setup instructions in a disclosure. Stack field and option columns in narrow containers.

The theme registry lives in `Dashboard/src/shared/ui/dashboardTheme.ts`. Theme colors live in `Dashboard/src/styles/themes/`. Shared settings roles and actions live in `Dashboard/src/styles/settings.css` with Minimal defaults in `Dashboard/src/styles/themes/minimal-settings.css`. Inspect new screens alongside an existing Dashboard screen and check keyboard focus, contrast, and narrow widths.

### iOS application direction

The owner approved a consistent native iOS treatment on 2026-10-27. Use the existing neutral Inbox canvas, system blue for actions and selection, native navigation bars, grouped settings, semantic text styles and system controls. Purple is no longer an interface accent or review-state color. Keep semantic success, warning and destructive colors. User content and agent artwork have their own colors.

Use one navigation title per screen. Keep explanatory copy secondary, place error and empty states directly on the canvas, and use a clearly labelled standard-size retry action. Avoid nested outlined fields, tiny capsule actions, decorative borders and glass on form content. Reserve Liquid Glass for navigation and floating controls. Text fields have persistent accessible labels, appropriate keyboards and comfortable touch targets; multiline editors retain their technical typeface when editing code or configuration. Validate the normal, loading, empty and failed states on Simulator.

### Desktop application direction

The owner approved a Claude-inspired **neutral charcoal desktop chat** on 2026-10-18. This is a desktop-specific palette: canvas `#191919`, sidebar `#151515`, composer `#252525`, selection `#2b2b2b`, borders `#343434`, primary text `#e8e6e3`, and muted text `#979591`. Keep surfaces flat and free of green tint. The `sloppy.` wordmark is entirely off-white on this desktop surface. Agent colors and small semantic status/diff colors may remain.

Use a readable central transcript and a compact single-line desktop composer that grows with the text up to its native scrolling limit. Keep attachment and send/dictation buttons inside the outlined input. Place server, model, reasoning/mode and context controls in a separate unboxed row below that outline. Preserve one native text editor while the field grows so focus and selection remain stable. Desktop composer references render as atomic inline links with a type icon and a readable title. Keep the underlying command, file path or full session URL in the wire text; copy, Undo, draft switching and failed/queued delivery retain it and its typed destination. Clicking opens the matching side-panel file, conversation, skill source or command help without sending or replacing the primary chat. Preserve the source server for inserted references. On desktop, place command suggestions in a real layout region above the composer so native wheel/trackpad scrolling reaches the list; keep this popup out of the composer height reported to the transcript. Keep the iPhone/iPad layout and width limits separate from macOS. The right context column consists of separate compact blocks with thin outlines and open space between them; it has no continuous sidebar fill or vertical divider. Keep this workspace column present across desktop sections and while the independent tool dock is open. Keep the native NavigationSplitView outside dock sizing/clipping containers; compose the inspector and tools inside its detail column so the sidebar keeps native titlebar layering and the first transcript row stays below window chrome. The top-right side-panel button opens the browser/terminal/files dock; it must not hide the context blocks. Project section navigation belongs in a compact labelled block, not a full-height icon rail. Desktop sidebar chat rows and cards use titles without agent portraits; show activity and approval indicators at the trailing edge. Chat list rows retain the leading text inset and show only the chat title, without project or instance subtitles. Worker history belongs in a collapsible block, not a persistent composer banner; active approvals and queued messages remain beside the input. Tool activity is muted, expandable text directly on the transcript canvas, without a card background. Show actual session/project data; omit unavailable result/progress sections. Mobile layouts and the editorial brand palette retain their existing direction.

The empty desktop chat uses a low-contrast, grayscale animated ASCII wave field around its greeting and starter actions. Fill the available chat canvas at every window width, with a smooth transparency fade along all four edges. Keep the central reading area clear, remove the field when the transcript appears, and show a still frame for Reduce Motion or an inactive scene. The decoration must not intercept input or appear in accessibility navigation.

The same desktop direction applies to agents, projects, Attention, schedules, usage, Sites, artifacts, pull requests, connection screens and Settings. Use `DesktopAppearance.swift` for shared outlined panels, flat form surfaces, restrained primary buttons and bounded page widths. Keep semantic status colors and code/diff colors; use neutral selection and chrome. Avoid floating shadows on Kanban cards, glass treatments on content panels and uppercase styling for entity names. Preserve the mobile treatment through the shared modifiers' platform branches.

Opening an empty desktop tool dock starts a browser tab directly, with its URL bar and a start page containing Changes, Terminal, Files, Side chat and More tools. The tab-strip plus button opens another browser tab; the adjacent tools menu remains available on loaded pages and other tool tabs. Choosing Side chat starts a blank independent chat in the current project; create a separate session on its first message rather than opening the project’s existing long chat. Reopening the dock retains the selected tab and its page or conversation. Closing the last visible tab, including with Command-W, hides the tool dock; opening it again starts a fresh browser tab. Keep the persistent workspace blocks independent of this dock.

- Keep navigation, inputs, actions, and status readable. Use containers when functional grouping helps users; avoid adding cards merely to decorate a screen.
- Separate rows with thin lines or restrained surface changes.
- Keep native controls, focus behavior, selection, scrolling, accessibility identifiers, and platform semantics.
- Preserve repository interaction rules, including the Dashboard's custom `.actor-team-search` dropdown pattern.
- Do not impose the presentation's fixed canvas or exact pixel sizes on product screens.
- Keep the wordmark consistent even when surrounding UI uses native text styles.

## Responsive layouts and verification

A presentation may use a scaled desktop canvas; mobile reading layouts must reflow. Stack columns and comparison rows when needed. Long labels must not force the document wider than the viewport. Do not fix overflow by shrinking text until it becomes unreadable.

Check relevant light and dark surfaces, logo spelling and color, typography, alignment, contrast, and actual viewport behavior. For presentations, also inspect all slides, speaker overlays, navigation, and print output. For app UI, inspect the affected running screen using the project's normal platform workflow.

## Existing implementation and migration

The default Dashboard surface uses the neutral dark Minimal theme. The selectable Brutalist theme retains the original acid-lime and monospaced treatment. Editorial material uses the brand palette above. Follow the guidance for the surface you are changing and keep use of theme variants consistent within each screen.

This document supersedes the previous visual guidance on this page. Apply it within each requested task, preserving working behavior and unrelated changes. Documentation changes alone do not migrate the Dashboard, native clients, website, or docs theme.

## Reference files

- Original HTML presentation: stored separately from the repository; its design specification is preserved in this document.
- [Dark wordmark reference](/design/sloppy-wordmark-dark-reference.png)
- [Light wordmark reference](/design/sloppy-wordmark-light-reference.png)
- Repository instructions: `AGENTS.md`, section “Visual design and brand”

The specification and reference images live in this repository so future work does not depend on temporary clipboard paths or chat history.
